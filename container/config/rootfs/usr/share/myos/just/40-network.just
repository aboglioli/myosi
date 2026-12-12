[group('network')]
network:
    @nmcli general status
    @nmcli device status

[group('network')]
wifi *args:
    nmcli device wifi {{args}}

[group('network')]
firewall:
    @firewall-cmd --get-active-zones
    @firewall-cmd --list-all
