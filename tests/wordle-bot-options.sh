# Checks that modules/wordle-bot.nix sets up the bot as the plan says.
# Run: scripts/nix.sh sh tests/wordle-bot-options.sh   (FLAKE=path:/repo from a git worktree)
c=${FLAKE:-.}#nixosConfigurations.indehome.config
r=0
chk() { v=$(nix eval --json "$c.$1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 = $v (want $2)"; r=1; fi; }
has() { if nix eval --json "$c.$1" 2>/dev/null | grep -qF -- "$2"; then echo "ok   $1 has $2"; else echo "FAIL $1 lacks $2"; r=1; fi; }
u=systemd.services.wordle-bot
has $u.wantedBy multi-user.target
has $u.after matrix-synapse.service
has $u.after matrix-authentication-service.service
has $u.wants matrix-synapse.service
chk $u.serviceConfig.LoadCredential '["config:/run/secrets/rendered/wordle-bot.json","password:/run/secrets/matrix_password_wordle"]'
chk $u.serviceConfig.DynamicUser true
chk $u.serviceConfig.Restart '"always"'
chk $u.serviceConfig.IPAddressDeny '"any"'
chk $u.serviceConfig.IPAddressAllow '["localhost"]'
chk $u.serviceConfig.MemoryMax '"64M"'
has $u.serviceConfig.ExecStart '-wordle-bot %d/config'
chk indehome.matrix.accounts.wordle '"/run/secrets/matrix_password_wordle"'
chk indehome.matrix.accounts.indegrowl '"/run/secrets/matrix_password_indegrowl"'
has sops.secrets.matrix_password_wordle.restartUnits wordle-bot.service
has 'sops.templates."wordle-bot.json".restartUnits' wordle-bot.service
chk 'sops.templates."wordle-bot.json".mode' '"0400"'
# The config names the room and players through the placeholder, never a real domain.
P=$(nix eval --raw "$c.sops.placeholder.matrix_domain" 2>/dev/null)
v=$(nix eval --raw "$c.sops.templates.\"wordle-bot.json\".content" 2>/dev/null)
want="{\"device_id\":\"WORDLEBOT\",\"display_name\":\"Wordle\",\"homeserver\":\"http://127.0.0.1:8008\",\"mas\":\"http://127.0.0.1:8090\",\"players\":{\"@indegrowl:$P\":\"I\",\"@lunastixx:$P\":\"L\"},\"room\":\"#wordle:$P\",\"start_puzzle\":1995,\"user\":\"wordle\"}"  # toJSON sorts keys
if [ -n "$P" ] && [ "$v" = "$want" ]; then echo "ok   wordle-bot.json content"; else echo "FAIL wordle-bot.json content = $v"; r=1; fi
exit $r
