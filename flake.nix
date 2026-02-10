{
  description = "Anytune - Generic adaptive tuning library";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};

        erlang = pkgs.erlang_27;
        elixir = pkgs.beam.packages.erlang_27.elixir_1_18;
      in
      {
        devShells.default = pkgs.mkShell {
          buildInputs = [
            erlang
            elixir
            pkgs.rebar3
            pkgs.python312
          ] ++ pkgs.lib.optionals pkgs.stdenv.isLinux [
            pkgs.inotify-tools
          ] ++ pkgs.lib.optionals pkgs.stdenv.isDarwin [
            pkgs.fswatch
          ];

          shellHook = ''
            export MIX_HOME="$PWD/.nix-mix"
            export HEX_HOME="$PWD/.nix-hex"
            export ERL_AFLAGS="-kernel shell_history enabled"
            export PATH="$MIX_HOME/bin:$MIX_HOME/escripts:$HEX_HOME/bin:$PATH"
            mkdir -p $MIX_HOME $HEX_HOME

            # Python venv for ML dependencies
            if [ ! -d .venv ]; then
              python3 -m venv .venv
              .venv/bin/pip install --quiet numpy scikit-optimize prophet
            fi
            export PATH="$PWD/.venv/bin:$PATH"
          '';
        };
      });
}
