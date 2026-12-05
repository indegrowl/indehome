# The Wordle bot (@wordle): keeps one pinned line with inde's and luna's Wordle streaks in
# #wordle (pkgs/wordle-bot; docs/superpowers/specs/2026-12-05-wordle-bot-design.md).
# It keeps nothing on disk: on every start it reads the room's history again. Its account is one
# of indehome.matrix.accounts; its config names the room and players through the server name, so
# it is rendered by sops (the name is never in this repo or the store). It talks only to
# Synapse and MAS on localhost.
{ config, lib, pkgs, ... }:
let
  cfg = config.indehome.wordleBot;
  ph = config.sops.placeholder;
in
{
  options.indehome.wordleBot = {
    configFile = lib.mkOption {
      type = lib.types.str;
      default = config.sops.templates."wordle-bot.json".path;
      description = "The bot's JSON config (room, players, start puzzle), rendered by sops.";
    };
    passwordFile = lib.mkOption {
      type = lib.types.str;
      default = config.sops.secrets.matrix_password_wordle.path;
      description = "The @wordle account's password.";
    };
  };

  config = {
    sops.templates."wordle-bot.json" = {
      mode = "0400";
      restartUnits = [ "wordle-bot.service" ];
      content = builtins.toJSON {
        homeserver = "http://127.0.0.1:8008";
        mas = "http://127.0.0.1:8090";
        user = "wordle";
        device_id = "WORDLEBOT";
        display_name = "Wordle";
        room = "#wordle:${ph.matrix_domain}";
        players = {
          "@indegrowl:${ph.matrix_domain}" = "I";
          "@lunastixx:${ph.matrix_domain}" = "L";
        };
        start_puzzle = 1995;
      };
    };
    sops.secrets.matrix_password_wordle.restartUnits = [ "wordle-bot.service" ];

    systemd.services.wordle-bot = {
      description = "Wordle streak board in #wordle";
      wantedBy = [ "multi-user.target" ];
      after = [ "matrix-synapse.service" "matrix-authentication-service.service" ];
      wants = [ "matrix-synapse.service" "matrix-authentication-service.service" ];
      serviceConfig = {
        ExecStart = "${lib.getExe pkgs.python3} ${../pkgs/wordle-bot} %d/config";
        LoadCredential = [ "config:${cfg.configFile}" "password:${cfg.passwordFile}" ];
        DynamicUser = true;
        Restart = "always";
        RestartSec = 30;
        MemoryMax = "64M";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        NoNewPrivileges = true;
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
        IPAddressAllow = [ "localhost" ];
        IPAddressDeny = "any";
      };
    };
  };
}
