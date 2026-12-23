#!/usr/bin/env bash
# Flush the host DNS resolver cache. Non-fatal if unavailable.

flush_dns_cache() {
    print_task "Flushing DNS cache..."
    # Without systemd-resolved there is no host resolver cache to flush
    if ! command -v resolvectl &>/dev/null || ! systemctl is-active systemd-resolved &>/dev/null; then
        print_task_skip
    elif sudo resolvectl flush-caches 2>/dev/null; then
        print_task_done
    else
        print_task_fail
        print_warning "Failed to flush DNS cache."
    fi
}
