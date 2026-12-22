# ik-os-next recipes, imported by Dakota's ujust entry point.

# Build and install Omnissa Horizon Client as a Flatpak (downloads from Omnissa)
install-horizon:
    /usr/libexec/ik-os/install-horizon

# Install Lansweeper's LsAgent, which reports to the company's Lansweeper server
install-lansweeper:
    sudo /usr/libexec/ik-os/install-lansweeper

# Remove Lansweeper's LsAgent
remove-lansweeper:
    sudo /usr/libexec/ik-os/install-lansweeper --remove
