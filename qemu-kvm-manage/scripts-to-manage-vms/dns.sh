#!/usr/bin/env bash
#----------------------------------------------------------------------------------------#
# Script Name: dns.sh                                                               #
# Description: Manage DNS records for the tux2lab infrastructure                         #
# If you encounter any issues with this script, or have suggestions or feature requests, #
# please open an issue at: https://github.com/Muthukumar-Subramaniam/tux2lab/issues   #
#----------------------------------------------------------------------------------------#
set -euo pipefail

source /tux2lab/common-utils/color-functions.sh
source /tux2lab/qemu-kvm-manage/scripts-to-manage-vms/functions/defaults.sh

# Let dnsbinder handle --help directly (no resolvectl needed for help)
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    sudo /tux2lab/named-manage/dnsbinder.sh --help
    exit 0
fi

# ====== PREREQUISITE: lab bridge must be up ======
if ! ip link show "${lab_infra_bridge_interface}" &>/dev/null; then
    print_error "${lab_infra_bridge_interface} interface is not available!"
    print_info "Start the lab infrastructure first: tux2lab start"
    exit 1
fi

# ====== CONFIGURE DNS RESOLUTION ======
source /tux2lab/shared-functions/host-lab-dns.sh
configure_host_lab_dns "${lab_infra_bridge_interface}" "${lab_infra_server_ipv4_address}" \
    "${lab_infra_server_ipv6_address}" "${lab_infra_domain_name}"

# ====== INVOKE DNSBINDER ======
print_info "Invoking dnsbinder utility..."

exit_code=0
sudo /tux2lab/named-manage/dnsbinder.sh "$@" || exit_code=$?

source /tux2lab/shared-functions/flush-dns-cache.sh
flush_dns_cache

exit $exit_code
