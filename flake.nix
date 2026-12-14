{
  description = "MTN DevEnv";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = {
    self,
    nixpkgs,
  }: let
    system = "x86_64-linux";
    pkgs = import nixpkgs {inherit system;};
  in {
    devShells.${system}.default = pkgs.mkShell {
      packages = with pkgs; [
        gleam
        erlang
        rebar3
        git
        watchexec
        sqlite
        gcc
        gnumake
        pkg-config
      ];

      shellHook = ''
        echo "MTN DevEnv"
        echo "Gleam: $(gleam --version)"
        echo "Erlang: $(erl -noshell -eval 'io:format("~s~n", [erlang:system_info(otp_release)]), halt().' 2>/dev/null)"
      '';
    };
  };
}
