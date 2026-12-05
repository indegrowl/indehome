{
  description = "indehome: the home server, declared";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    comin = {
      url = "github:nlewo/comin";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Network namespace whose only exit is a WireGuard tunnel (Surfshark). Has no inputs of its own.
    vpn-confinement.url = "github:Maroka-chan/VPN-Confinement";
  };

  outputs = { self, nixpkgs, sops-nix, comin, ... }@inputs:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      nixosConfigurations.indehome = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit inputs; };
        modules = [ ./hosts/indehome ];
      };
      # The desktop's build VM for the Matrix import (modules/matrix-build.nix).
      nixosConfigurations.matrix-build = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit inputs; };
        modules = [ ./hosts/matrix-build ];
      };

      checks.${system} = {
        ssh-firewall = import ./tests/ssh-firewall.nix { inherit pkgs inputs; };
        media-storage = import ./tests/media-storage.nix { inherit pkgs inputs; };
        qbittorrent-vpn = import ./tests/qbittorrent-vpn.nix { inherit pkgs inputs; };
        prowlarr = import ./tests/prowlarr.nix { inherit pkgs inputs; };
        arr = import ./tests/arr.nix { inherit pkgs inputs; };
        matrix = import ./tests/matrix.nix { inherit pkgs inputs; };
        matrix-build-vm = import ./tests/matrix-build.nix { inherit pkgs inputs; };
        connectivity-guard = pkgs.runCommand "connectivity-guard-tests"
          { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.shellcheck ]; } ''
            shellcheck ${./pkgs/connectivity-guard.sh}
            bash ${./tests/connectivity-guard.sh} ${./pkgs/connectivity-guard.sh}
            touch $out
          '';
        db-dump = pkgs.runCommand "db-dump-tests"
          { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.util-linux pkgs.shellcheck ]; } ''
            shellcheck ${./pkgs/db-dump.sh}
            bash ${./tests/db-dump.sh} ${./pkgs/db-dump.sh}
            touch $out
          '';
        matrix-move = pkgs.runCommand "matrix-move-tests"
          { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.findutils pkgs.gnugrep pkgs.shellcheck ]; } ''
            shellcheck ${./pkgs/matrix-move.sh}
            bash ${./tests/matrix-move.sh} ${./pkgs/matrix-move.sh}
            touch $out
          '';
        matrix-build-script = pkgs.runCommand "matrix-build-script-tests"
          { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.gnugrep pkgs.openssl pkgs.openssh pkgs.shellcheck ]; } ''
            shellcheck ${./scripts/matrix-build.sh}
            bash ${./tests/matrix-build-script.sh} ${./scripts/matrix-build.sh}
            touch $out
          '';
        matrix-import-unit = pkgs.runCommand "matrix-import-unit-tests"
          { nativeBuildInputs = [ pkgs.python3 ]; } ''
            mkdir pkgs tests
            cp -r ${./pkgs/matrix-import} pkgs/matrix-import
            cp -r ${./tests/matrix-import} tests/matrix-import
            python3 -m unittest discover -s tests/matrix-import -v
            touch $out
          '';
        wordle-bot-unit = pkgs.runCommand "wordle-bot-unit-tests"
          { nativeBuildInputs = [ pkgs.python3 ]; } ''
            mkdir pkgs tests
            cp -r ${./pkgs/wordle-bot} pkgs/wordle-bot
            cp -r ${./tests/wordle-bot} tests/wordle-bot
            python3 -m unittest discover -s tests/wordle-bot -v
            touch $out
          '';
        matrix-accounts = pkgs.runCommand "matrix-accounts-shellcheck"
          { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
            shellcheck ${./pkgs/matrix-accounts.sh}
            touch $out
          '';
        vps-matrix-setup = pkgs.runCommand "vps-matrix-setup-tests"
          { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.gawk pkgs.caddy pkgs.shellcheck ]; } ''
            shellcheck ${./scripts/vps-matrix-setup.sh}
            bash ${./tests/vps-matrix-setup.sh} ${./scripts/vps-matrix-setup.sh}
            touch $out
          '';
        qbt-password-hash = pkgs.runCommand "qbt-password-hash-tests"
          { nativeBuildInputs = [ pkgs.bash pkgs.python3 ]; } ''
            bash ${./tests/qbt-password-hash.sh} ${./scripts/qbt-password-hash.py}
            touch $out
          '';
        arr-setup = pkgs.runCommand "arr-setup-tests"
          { nativeBuildInputs = [ pkgs.python3 ]; } ''
            python3 ${./tests/arr-setup-test.py} ${./pkgs/arr-setup.py}
            touch $out
          '';
        laptop-scripts = pkgs.runCommand "laptop-scripts-tests"
          { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.shellcheck ]; } ''
            shellcheck -s bash ${./pkgs/charge-cap.sh} ${./pkgs/backlights-off.sh} ${./pkgs/comin-kick.sh}
            mkdir -p pkgs tests
            cp ${./pkgs/charge-cap.sh} pkgs/charge-cap.sh
            cp ${./pkgs/backlights-off.sh} pkgs/backlights-off.sh
            cp ${./pkgs/comin-kick.sh} pkgs/comin-kick.sh
            cp ${./tests/laptop-scripts.sh} tests/laptop-scripts.sh
            cp ${./tests/comin-kick.sh} tests/comin-kick.sh
            bash tests/laptop-scripts.sh
            bash tests/comin-kick.sh
            touch $out
          '';
      };
    };
}
