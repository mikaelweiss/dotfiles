{
  # Each night the machine switches to what main pins. nix-update moves the pins.
  system.autoUpgrade = {
    enable = true;
    flake = "github:MikaelWeiss/dotfiles?dir=nix";
    upgrade = false;
    dates = "04:00";
    randomizedDelaySec = "30min";
  };
}
