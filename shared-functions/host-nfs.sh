#!/usr/bin/env bash
#----------------------------------------------------------------------------------------#
# Shared NFS functions for host-side NFS server management.                              #
# NFS runs on the host (not in the container) because the kernel NFS server              #
# cannot serve host-side ISO submounts from inside a container due to mount               #
# namespace isolation.                                                                   #
#----------------------------------------------------------------------------------------#

readonly NFS_EXPORTS_DROPIN="/etc/exports.d/tux2lab.exports"
readonly NFS_CONF_BACKUP="/tux2lab-data/nfs/nfs.conf.original"
readonly NFS_CONF_DROPIN="/etc/nfs.conf.d/tux2lab.conf"
readonly NFS_ISO_MOUNTS_CONF="/tux2lab-data/iso-mounts.conf"
readonly NFS_ISO_MOUNT_BASE="/tux2lab-data/os-repos"

# Detect the correct systemd NFS service name
_nfs_service_name() {
    if systemctl list-unit-files nfs-server.service &>/dev/null; then
        echo "nfs-server"
    elif systemctl list-unit-files nfs-kernel-server.service &>/dev/null; then
        echo "nfs-kernel-server"
    else
        echo ""
    fi
}

# True if /etc/nfs.conf is the two-line file tux2lab writes when the host has none
_is_tux2lab_created_nfs_conf() {
    local created_re=$'^\\[nfsd\\]\nhost = [^\n]+$'
    [[ ! -f "${NFS_CONF_BACKUP}" && -f /etc/nfs.conf && "$(cat /etc/nfs.conf)" =~ ${created_re} ]]
}

# Set [nfsd] host= to bind to bridge IPs only
_patch_nfs_conf() {
    local nfs_hosts="$1"
    # Older versions created this file on hosts like openSUSE, hiding the vendor /usr/etc/nfs.conf
    if _is_tux2lab_created_nfs_conf; then
        sudo rm -f /etc/nfs.conf
    fi
    if [[ -f /etc/nfs.conf ]]; then
        # Backup original before first patch
        if [[ ! -f "${NFS_CONF_BACKUP}" ]]; then
            sudo cp /etc/nfs.conf "${NFS_CONF_BACKUP}"
        fi
        if grep -q '^\[nfsd\]' /etc/nfs.conf; then
            # Remove any existing host line (commented or not) under [nfsd]
            sudo sed -i '/^\[nfsd\]/,/^\[/{/^[# ]*host *=/d}' /etc/nfs.conf
            # Add host= after [nfsd]
            sudo sed -i "/^\[nfsd\]/a host = ${nfs_hosts}" /etc/nfs.conf
        else
            printf '\n[nfsd]\nhost = %s\n' "${nfs_hosts}" | sudo tee -a /etc/nfs.conf &>/dev/null
        fi
    elif [[ -d /etc/nfs.conf.d ]]; then
        printf '[nfsd]\nhost = %s\n' "${nfs_hosts}" | sudo tee "${NFS_CONF_DROPIN}" &>/dev/null
    else
        printf '[nfsd]\nhost = %s\n' "${nfs_hosts}" | sudo tee /etc/nfs.conf &>/dev/null
    fi
}

# Restore original /etc/nfs.conf from backup and remove tux2lab NFS config
_restore_nfs_conf() {
    if [[ -f "${NFS_CONF_BACKUP}" ]]; then
        sudo cp "${NFS_CONF_BACKUP}" /etc/nfs.conf
    elif _is_tux2lab_created_nfs_conf; then
        sudo rm -f /etc/nfs.conf
    fi
    sudo rm -f "${NFS_CONF_DROPIN}"
}

# Print the export line for each mounted ISO, derived from the base export.
# Under crossmnt every ISO mount inherits fsid=1 from /tux2lab-data, so nfsd can resolve
# an ISO file handle to the parent export and clients get "Stale file handle".
# Each ISO gets its own fsid, stable across restarts, so handles stay unambiguous.
# Usage: _nfs_iso_export_lines <skip_distro/version or empty>
_nfs_iso_export_lines() {
    local skip="${1:-}" base_line iso_file distro version mount_dir fsid
    base_line=$(head -n1 /tux2lab-data/nfs/exports)
    [[ -f "${NFS_ISO_MOUNTS_CONF}" ]] || return 0
    while IFS=$' \t' read -r iso_file distro version; do
        [[ -z "${iso_file}" || "${iso_file}" == \#* ]] && continue
        [[ "${distro}/${version}" == "${skip}" ]] && continue
        mount_dir="${NFS_ISO_MOUNT_BASE}/${distro}/${version}"
        mountpoint -q "${mount_dir}" 2>/dev/null || continue
        fsid=$(( 100 + $(printf '%s' "${distro}/${version}" | cksum | cut -d' ' -f1) % 1000000000 ))
        sed -e "s|^/tux2lab-data|${mount_dir}|" -e "s|fsid=1|fsid=${fsid}|g" -e 's|,crossmnt||g' <<< "${base_line}"
    done < "${NFS_ISO_MOUNTS_CONF}"
}

# Install the exports drop-in: base export plus one export per mounted ISO
# Usage: _write_nfs_exports_dropin <skip_distro/version or empty>
_write_nfs_exports_dropin() {
    sudo mkdir -p /etc/exports.d
    { cat /tux2lab-data/nfs/exports; _nfs_iso_export_lines "${1:-}"; } | sudo tee "${NFS_EXPORTS_DROPIN}" >/dev/null
}

# Re-export after an ISO is mounted or about to be unmounted. No-op when NFS is not set up.
# Usage: refresh_host_nfs_exports [skip_distro/version]
refresh_host_nfs_exports() {
    [[ -f "${NFS_EXPORTS_DROPIN}" ]] || return 0
    _write_nfs_exports_dropin "${1:-}"
    sudo exportfs -ra &>/dev/null || true
}

# Start NFS server on host
# Usage: start_host_nfs <ipv4_address> <ipv6_address>
start_host_nfs() {
    local ipv4="$1" ipv6="$2"
    if [[ ! -f /tux2lab-data/nfs/exports ]]; then return 0; fi

    print_task "Starting NFS server on host..."
    _write_nfs_exports_dropin
    # Remove any stale tux2lab entries from /etc/exports (legacy cleanup)
    sudo sed -i '/tux2lab-data/d' /etc/exports 2>/dev/null || true
    _patch_nfs_conf "${ipv4},${ipv6}"

    local svc err=""
    svc=$(_nfs_service_name)
    # host= is read only at server start; restart only if not yet bound, as restarts trigger the NFSv4 grace period
    if [[ -z "${svc}" ]]; then
        err="NFS server service not found. Run: /tux2lab/setup/setup-host.sh"
    elif ! systemctl is-active "${svc}" &>/dev/null; then
        sudo systemctl start "${svc}" &>/dev/null || err="Failed to start ${svc}. Check: sudo journalctl -u ${svc} -n 20"
    elif [[ "$(ss -ltn 'sport = :2049' 2>/dev/null)" != *" ${ipv4}:2049"* ]]; then
        sudo systemctl restart "${svc}" &>/dev/null || err="Failed to restart ${svc}. Check: sudo journalctl -u ${svc} -n 20"
    fi
    if [[ -z "${err}" ]] && ! sudo exportfs -ra &>/dev/null; then
        err="Failed to export /tux2lab-data. Check: sudo exportfs -ra"
    fi

    if [[ -n "${err}" ]]; then
        print_task_fail
        print_warning "${err}"
    else
        print_task_done
    fi
}

# Stop NFS server on host and restore config
stop_host_nfs() {
    # Check if there's anything NFS-related to stop
    local svc
    svc=$(_nfs_service_name)
    local nfs_active=false
    if [[ -n "${svc}" ]] && systemctl is-active "${svc}" &>/dev/null; then
        nfs_active=true
    fi
    if ! $nfs_active && [[ ! -f "${NFS_EXPORTS_DROPIN}" ]] && [[ ! -f "${NFS_CONF_BACKUP}" ]] && [[ ! -f "${NFS_CONF_DROPIN}" ]]; then
        print_task "Stopping NFS server on host..."
        print_task_skip
        return 0
    fi

    print_task "Stopping NFS server on host..."
    sudo exportfs -ua 2>/dev/null || true
    sudo rm -f "${NFS_EXPORTS_DROPIN}"
    if $nfs_active; then
        sudo systemctl stop "${svc}" 2>/dev/null || true
    fi
    _restore_nfs_conf
    print_task_done
}
