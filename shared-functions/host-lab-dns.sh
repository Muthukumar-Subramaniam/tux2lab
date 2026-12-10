#!/usr/bin/env bash
#----------------------------------------------------------------------------------------#
# Points the host resolver at the lab DNS for the lab domain via systemd-resolved.       #
# Hosts without systemd-resolved reach the engine and VMs through /etc/hosts.            #
#----------------------------------------------------------------------------------------#

# Usage: configure_host_lab_dns <bridge> <ipv4_address> <ipv6_address> <domain>
configure_host_lab_dns() {
    local bridge="$1" ipv4="$2" ipv6="$3" domain="$4" err

    print_task "Configuring lab DNS on host (${bridge})..."
    if ! command -v resolvectl &>/dev/null || ! systemctl is-active systemd-resolved &>/dev/null; then
        print_task_skip
        print_info "systemd-resolved is not running; the host resolves lab VMs through /etc/hosts."
        return 0
    fi

    # Plain domain (not ~domain) so it also acts as a search domain for short names
    if err=$(sudo resolvectl dns "${bridge}" "${ipv4}" "${ipv6}" 2>&1) \
        && err=$(sudo resolvectl domain "${bridge}" "${domain}" 2>&1); then
        print_task_done
    else
        print_task_fail
        print_warning "${err}"
    fi
}
