# Checks that modules/arr.nix (Radarr, Sonarr, their setup services, Recyclarr) is set up on the
# laptop as the spec says. Run: scripts/nix.sh sh tests/arr-options.sh
c=.#nixosConfigurations.indehome.config
r=0
chk() { v=$(nix eval --json "$c.$1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 = $v (want $2)"; r=1; fi; }
hasnt() { v=$(nix eval --json "$c.$1" 2>/dev/null) || { echo "FAIL $1 MISSING"; r=1; return; }; if printf '%s' "$v" | grep -qF "$2"; then echo "FAIL $1 has $2"; r=1; else echo "ok   $1 lacks $2"; fi; }
has() { if nix eval --json "$c.$1" 2>/dev/null | grep -qF "$2"; then echo "ok   $1 has $2"; else echo "FAIL $1 lacks $2"; r=1; fi; }

# Memory caps.
chk systemd.services.radarr.serviceConfig.MemoryMax '"1G"'
chk systemd.services.sonarr.serviceConfig.MemoryMax '"1G"'
chk systemd.services.recyclarr.serviceConfig.MemoryMax '"512M"'

# Never on the bare root disk: the apps and their setups wait for the media image.
for s in radarr sonarr radarr-setup sonarr-setup; do
  has systemd.services.$s.unitConfig.RequiresMountsFor '"/srv/media"'
  has systemd.services.$s.after media-layout.service
done

# On the host, not in surf, like Prowlarr since 2026-12-05; only qBittorrent is in surf.
for s in radarr sonarr radarr-setup sonarr-setup prowlarr prowlarr-setup; do
  chk systemd.services.$s.vpnConfinement.enable false
done
chk systemd.services.qbittorrent.vpnConfinement.enable true

# Files: group media, group-writable.
for a in radarr sonarr; do
  has users.users.$a.extraGroups '"media"'
  chk systemd.services.$a.serviceConfig.UMask '"0002"'
done

# Web pages: home network only; never the VPS tunnel.
has networking.firewall.extraInputRules 'ip saddr 192.168.1.0/24 tcp dport { 7878, 8989 } accept'
# Prowlarr is on the host: nothing in surf reaches the host any more.
hasnt networking.firewall.extraInputRules surf-br
# Prowlarr's setup runs after the apps' setups (first start: apps ready before applications are added).
has systemd.services.prowlarr-setup.after radarr-setup.service
has systemd.services.prowlarr-setup.after sonarr-setup.service
chk vpnNamespaces.surf.allowedEgress '[]'
rules=$(nix eval --raw "$c.networking.firewall.extraInputRules" 2>/dev/null)
if printf '%s\n' "$rules" | grep '10\.77' | grep -qE '7878|8989'; then echo "FAIL a rule opens 7878/8989 to 10.77"; r=1; else echo "ok   no 10.77 rule for 7878/8989"; fi
hasnt networking.firewall.allowedTCPPorts 7878
hasnt networking.firewall.allowedTCPPorts 8989
chk services.radarr.openFirewall false
chk services.sonarr.openFirewall false

# App settings (environment variables) and the API key from the sops-rendered file.
for a in radarr sonarr; do
  A=$(echo $a | tr a-z A-Z)
  port=$([ $a = radarr ] && echo 7878 || echo 8989)
  chk systemd.services.$a.environment.${A}__SERVER__PORT "\"$port\""
  chk systemd.services.$a.environment.${A}__AUTH__METHOD '"Forms"'
  chk systemd.services.$a.environment.${A}__AUTH__REQUIRED '"Enabled"'
  chk systemd.services.$a.environment.${A}__LOG__LEVEL '"info"'
  chk systemd.services.$a.environment.${A}__LOG__ANALYTICSENABLED '"false"'
  chk systemd.services.$a.environment.${A}__UPDATE__MECHANISM '"external"'
  chk services.$a.environmentFiles "[\"/run/secrets/rendered/$a.env\"]"
  hasnt systemd.services.$a.environment APIKEY
done

# Setup services: oneshot on the host, bounded retries, own state dir.
for a in radarr sonarr; do
  s=$a-setup
  chk systemd.services.$s.serviceConfig.Type '"oneshot"'
  chk systemd.services.$s.serviceConfig.Restart '"on-failure"'
  chk systemd.services.$s.serviceConfig.RestartSec 30
  chk systemd.services.$s.serviceConfig.RemainAfterExit true
  chk systemd.services.$s.unitConfig.StartLimitIntervalSec '"1h"'
  chk systemd.services.$s.unitConfig.StartLimitBurst 20
  chk systemd.services.$s.serviceConfig.CapabilityBoundingSet '""'
  chk systemd.services.$s.serviceConfig.StateDirectory "\"arr-setup-$a\""
  chk systemd.services.$s.serviceConfig.StateDirectoryMode '"0700"'
  chk systemd.services.$s.serviceConfig.ProtectSystem '"strict"'
  chk systemd.services.$s.serviceConfig.NoNewPrivileges true
  chk systemd.services.$s.environment.ARR_SETUP_STATE "\"/var/lib/arr-setup-$a/state.json\""
  has systemd.services.$s.after $a.service
  has systemd.services.$s.partOf $a.service
  has systemd.services.$s.wantedBy $a.service
  has systemd.services.$s.restartTriggers arr-setup-$a.json
done

# Secrets: each change restarts what reads it.
has sops.secrets.radarr_api_key.restartUnits radarr.service
has sops.secrets.radarr_api_key.restartUnits prowlarr-setup.service
has sops.secrets.sonarr_api_key.restartUnits sonarr.service
has sops.secrets.sonarr_api_key.restartUnits prowlarr-setup.service
has sops.secrets.radarr_password.restartUnits radarr-setup.service
has sops.secrets.sonarr_password.restartUnits sonarr-setup.service
has sops.secrets.qbittorrent_password.restartUnits radarr-setup.service
has sops.secrets.qbittorrent_password.restartUnits sonarr-setup.service

# Order: apps -> Recyclarr -> setups. The setups want Recyclarr (never require it: a failed sync
# must not stop them), and Recyclarr pulls nothing back in (no restart loop). Daily at 05:00.
for a in radarr sonarr; do
  has systemd.services.recyclarr.after $a.service
  has systemd.services.$a-setup.after recyclarr.service
  has systemd.services.$a-setup.wants recyclarr.service
  hasnt systemd.services.$a-setup.requires recyclarr
  hasnt systemd.services.$a-setup.requisite recyclarr
  hasnt systemd.services.$a-setup.bindsTo recyclarr
done
chk systemd.services.recyclarr.wantedBy '[]'
hasnt systemd.services.recyclarr.wants setup
chk systemd.services.recyclarr.requires '[]'
hasnt systemd.services.recyclarr.after setup
has systemd.services.recyclarr.serviceConfig.ExecStartPre recyclarr-wait-for-apps
# A hung app or a stalled fetch must not hold the setups (ordered after it) forever.
chk systemd.services.recyclarr.serviceConfig.TimeoutStartSec '"15min"'
w=$(nix eval --raw "$c.systemd.services.recyclarr.serviceConfig.ExecStartPre" --apply 'l: builtins.readFile (builtins.elemAt l 1)' 2>/dev/null)
if printf '%s' "$w" | grep -q 'curl -sf --max-time 5 '; then echo "ok   wait script: curl --max-time 5"; else echo "FAIL wait script lacks curl --max-time 5"; r=1; fi
has systemd.services.recyclarr.after network-online.target
has systemd.services.recyclarr.wants network-online.target
# Profiles created by a later sync still get Radarr's languages: radarr-profiles after each
# successful sync. It pulls nothing in (no loop) and is not RemainAfterExit (runs every time).
chk systemd.services.recyclarr.unitConfig.OnSuccess '["radarr-profiles.service"]'
chk systemd.services.radarr-profiles.wants '[]'
chk systemd.services.radarr-profiles.requires '[]'
chk systemd.services.radarr-profiles.wantedBy '[]'
hasnt systemd.services.radarr-profiles.after recyclarr
hasnt systemd.services.radarr-profiles.serviceConfig RemainAfterExit
hasnt systemd.services.radarr-profiles.serviceConfig Restart
chk systemd.services.radarr-profiles.serviceConfig.Type '"oneshot"'
chk systemd.services.radarr-profiles.serviceConfig.CapabilityBoundingSet '""'
# The declaration is ExecStart's last word; substring keeps its store context (split doesn't).
v=$(nix eval --json "$c.systemd.services.radarr-profiles.serviceConfig.ExecStart" --apply 's: let n = builtins.stringLength (builtins.elemAt (builtins.split " " s) 4); in builtins.fromJSON (builtins.readFile (builtins.substring (builtins.stringLength s - n) n s))' 2>/dev/null || echo MISSING)
want='{"radarr":{"apiBase":"/api/v3","apiKeyFile":"/run/secrets/radarr_api_key","qualityProfileLanguages":{"English":"Any","Hindi":"Any","Original":"Any"},"url":"http://127.0.0.1:7878"}}'
if [ "$v" = "$want" ]; then echo "ok   radarr-profiles declaration: profiles only"; else echo "FAIL radarr-profiles declaration = $v (want $want)"; r=1; fi
chk systemd.services.recyclarr-on-change.serviceConfig.RemainAfterExit 'true'
chk systemd.services.recyclarr-on-change.wantedBy '["multi-user.target"]'
v=$(nix eval --json "$c" --apply 'y: builtins.elem (builtins.toJSON y.services.recyclarr.configuration) y.systemd.services.recyclarr-on-change.restartTriggers && builtins.elem y.indehome.recyclarr.settingsFile y.systemd.services.recyclarr-on-change.restartTriggers' 2>/dev/null || echo MISSING)
if [ "$v" = true ]; then echo "ok   recyclarr-on-change restarts on a configuration change"; else echo "FAIL recyclarr-on-change restartTriggers = $v"; r=1; fi
chk systemd.timers.recyclarr.timerConfig.OnCalendar '"*-*-* 05:00:00"'
y='y: let s = y.services.recyclarr.configuration; in'
ychk() { v=$(nix eval --json "$c" --apply "$y $1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   recyclarr: $1"; else echo "FAIL recyclarr: $1 = $v (want $2)"; r=1; fi; }
# Three profiles per app (owner, 2026-12-05), all from the preset's trash_id: Original (default),
# Hindi, English.
ychk 'map (p: p.name) s.radarr.radarr.quality_profiles' '["Original","Hindi","English"]'
ychk 'map (p: p.name) s.sonarr.sonarr.quality_profiles' '["Original","Hindi","English"]'
ychk 'map (p: p.trash_id) s.radarr.radarr.quality_profiles' '["d1d67249d3890e49bc12e275d989a7e9","d1d67249d3890e49bc12e275d989a7e9","d1d67249d3890e49bc12e275d989a7e9"]'
ychk 'map (p: p.trash_id) s.sonarr.sonarr.quality_profiles' '["72dae194fc92bf828f32cde7744e51a1","72dae194fc92bf828f32cde7744e51a1","72dae194fc92bf828f32cde7744e51a1"]'
# Every quality up to 1080p allowed; Original ranks the single qualities (remux, Raw-HD and the
# pre-release ones last); the dub profiles put the rest in one group so the format score decides.
# 2160p and BR-DISK never.
ychk 'map (p: map (q: q.name) (builtins.filter (q: q.enabled or true) p.qualities)) s.radarr.radarr.quality_profiles' '[["Bluray-1080p","WEB 1080p","HDTV-1080p","Bluray-720p","WEB 720p","HDTV-720p","Bluray-576p","Bluray-480p","WEB 480p","DVD-R","DVD","SDTV","Remux-1080p","Raw-HD","DVDSCR","REGIONAL","TELECINE","TELESYNC","CAM","WORKPRINT","Unknown"],["Up to 1080p","Remux-1080p","Raw-HD","DVDSCR","REGIONAL","TELECINE","TELESYNC","CAM","WORKPRINT","Unknown"],["Up to 1080p","Remux-1080p","Raw-HD","DVDSCR","REGIONAL","TELECINE","TELESYNC","CAM","WORKPRINT","Unknown"]]'
ychk 'map (p: map (q: q.name) (builtins.filter (q: !(q.enabled or true)) p.qualities)) s.radarr.radarr.quality_profiles' '[["BR-DISK","Remux-2160p","Bluray-2160p","WEB 2160p","HDTV-2160p"],["BR-DISK","Remux-2160p","Bluray-2160p","WEB 2160p","HDTV-2160p"],["BR-DISK","Remux-2160p","Bluray-2160p","WEB 2160p","HDTV-2160p"]]'
ychk 'map (p: map (q: q.name) (builtins.filter (q: q.enabled or true) p.qualities)) s.sonarr.sonarr.quality_profiles' '[["Bluray-1080p","WEB 1080p","HDTV-1080p","Bluray-720p","WEB 720p","HDTV-720p","Bluray-576p","Bluray-480p","WEB 480p","DVD","SDTV","Bluray-1080p Remux","Raw-HD","Unknown"],["Up to 1080p","Bluray-1080p Remux","Raw-HD","Unknown"],["Up to 1080p","Bluray-1080p Remux","Raw-HD","Unknown"]]'
ychk 'map (p: map (q: q.name) (builtins.filter (q: !(q.enabled or true)) p.qualities)) s.sonarr.sonarr.quality_profiles' '[["Bluray-2160p Remux","Bluray-2160p","WEB 2160p","HDTV-2160p"],["Bluray-2160p Remux","Bluray-2160p","WEB 2160p","HDTV-2160p"],["Bluray-2160p Remux","Bluray-2160p","WEB 2160p","HDTV-2160p"]]'
ychk 'map (p: (builtins.head p.qualities).qualities) (builtins.tail s.radarr.radarr.quality_profiles)' '[["Bluray-1080p","WEBRip-1080p","WEBDL-1080p","HDTV-1080p","Bluray-720p","WEBRip-720p","WEBDL-720p","HDTV-720p","Bluray-576p","Bluray-480p","WEBRip-480p","WEBDL-480p","DVD-R","DVD","SDTV"],["Bluray-1080p","WEBRip-1080p","WEBDL-1080p","HDTV-1080p","Bluray-720p","WEBRip-720p","WEBDL-720p","HDTV-720p","Bluray-576p","Bluray-480p","WEBRip-480p","WEBDL-480p","DVD-R","DVD","SDTV"]]'
ychk 'map (p: (builtins.head p.qualities).qualities) (builtins.tail s.sonarr.sonarr.quality_profiles)' '[["Bluray-1080p","WEBRip-1080p","WEBDL-1080p","HDTV-1080p","Bluray-720p","WEBRip-720p","WEBDL-720p","HDTV-720p","Bluray-576p","Bluray-480p","WEBRip-480p","WEBDL-480p","DVD","SDTV"],["Bluray-1080p","WEBRip-1080p","WEBDL-1080p","HDTV-1080p","Bluray-720p","WEBRip-720p","WEBDL-720p","HDTV-720p","Bluray-576p","Bluray-480p","WEBRip-480p","WEBDL-480p","DVD","SDTV"]]'
ychk 'map (p: (builtins.elemAt p.qualities 1).qualities) [ (builtins.head s.radarr.radarr.quality_profiles) (builtins.head s.sonarr.sonarr.quality_profiles) ]' '[["WEBRip-1080p","WEBDL-1080p"],["WEBRip-1080p","WEBDL-1080p"]]'
ychk 'map (p: [ p.min_format_score p.upgrade ]) (s.radarr.radarr.quality_profiles ++ s.sonarr.sonarr.quality_profiles)' '[[-5000000,{"allowed":true,"until_quality":"Bluray-1080p"}],[-5000000,{"allowed":true,"until_quality":"Up to 1080p","until_score":620000}],[-5000000,{"allowed":true,"until_quality":"Up to 1080p","until_score":620000}],[-5000000,{"allowed":true,"until_quality":"WEB 1080p"}],[-5000000,{"allowed":true,"until_quality":"Up to 1080p","until_score":620000}],[-5000000,{"allowed":true,"until_quality":"Up to 1080p","until_score":620000}]]'
# The presets' minimum sizes are 0: instance-wide in Radarr, per profile in Sonarr 5.
ychk 'builtins.all (q: q.min == 0) (s.radarr.radarr.quality_definition.qualities ++ builtins.concatMap (p: p.quality_definition.qualities) s.sonarr.sonarr.quality_profiles)' 'true'
ychk 'map (p: [ p.quality_definition.type (builtins.length p.quality_definition.qualities) ]) s.sonarr.sonarr.quality_profiles' '[["series",9],["series",9],["series",9]]'
ychk 'builtins.length s.radarr.radarr.quality_definition.qualities' '9'
ychk 's.sonarr.sonarr.custom_format_groups.skip' '["74aff4168620ed49dcc67e92b2c2a5b4"]'
ychk 'map (a: a.quality_definition.type) [ s.radarr.radarr s.sonarr.sonarr ]' '["movie","series"]'
ychk 'map (a: a.delete_old_custom_formats) [ s.radarr.radarr s.sonarr.sonarr ]' '[false,false]'
# Scores: dubs never in Original; BR-DISK, Extras (and 3D in Radarr) never anywhere; each dub
# profile: its language +50000, other languages never, resolution +1000..3000.
ychk 's.radarr.radarr.custom_formats' '[{"assign_scores_to":[{"name":"Original","score":-10000000}],"trash_ids":["d6e9318c875905d6cfb5bee961afcea9"]},{"assign_scores_to":[{"name":"English","score":-10000000},{"name":"Hindi","score":-10000000},{"name":"Original","score":-10000000}],"trash_ids":["ed38b889b31be83fda192888e2286d83","0a3f082873eb454bde444150b70253cc","b8cd450cbfa689c0259a01d9e29ba3d6"]},{"assign_scores_to":[{"name":"Hindi","score":500000}],"trash_ids":["indehome-audio-hindi"]},{"assign_scores_to":[{"name":"English","score":500000}],"trash_ids":["indehome-audio-english"]},{"assign_scores_to":[{"name":"Hindi","score":-10000000}],"trash_ids":["indehome-not-hindi-or-original"]},{"assign_scores_to":[{"name":"English","score":-10000000}],"trash_ids":["indehome-not-english-or-original"]},{"assign_scores_to":[{"name":"English","score":120000},{"name":"Hindi","score":120000}],"trash_ids":["indehome-resolution-1080p"]},{"assign_scores_to":[{"name":"English","score":80000},{"name":"Hindi","score":80000}],"trash_ids":["indehome-resolution-720p"]},{"assign_scores_to":[{"name":"English","score":40000},{"name":"Hindi","score":40000}],"trash_ids":["indehome-resolution-576p"]},{"assign_scores_to":[{"name":"English","score":40000},{"name":"Hindi","score":40000}],"trash_ids":["indehome-resolution-480p"]}]'
ychk 's.sonarr.sonarr.custom_formats' '[{"assign_scores_to":[{"name":"Original","score":-10000000}],"trash_ids":["ae575f95ab639ba5d15f663bf019e3e8"]},{"assign_scores_to":[{"name":"English","score":-10000000},{"name":"Hindi","score":-10000000},{"name":"Original","score":-10000000}],"trash_ids":["85c61753df5da1fb2aab6f2a47426b09","fbcb31d8dabd2a319072b84fc0b7249c"]},{"assign_scores_to":[{"name":"Hindi","score":500000}],"trash_ids":["indehome-audio-hindi"]},{"assign_scores_to":[{"name":"English","score":500000}],"trash_ids":["indehome-audio-english"]},{"assign_scores_to":[{"name":"Hindi","score":-10000000}],"trash_ids":["indehome-not-hindi-or-original"]},{"assign_scores_to":[{"name":"English","score":-10000000}],"trash_ids":["indehome-not-english-or-original"]},{"assign_scores_to":[{"name":"English","score":120000},{"name":"Hindi","score":120000}],"trash_ids":["indehome-resolution-1080p"]},{"assign_scores_to":[{"name":"English","score":80000},{"name":"Hindi","score":80000}],"trash_ids":["indehome-resolution-720p"]},{"assign_scores_to":[{"name":"English","score":40000},{"name":"Hindi","score":40000}],"trash_ids":["indehome-resolution-576p"]},{"assign_scores_to":[{"name":"English","score":40000},{"name":"Hindi","score":40000}],"trash_ids":["indehome-resolution-480p"]}]'
# Our own formats, as Recyclarr reads them (settings.yml's local providers); Hindi is 26 in
# Radarr, 27 in Sonarr.
v=$(nix eval --json "$c" --apply 'y: let f = y.indehome.recyclarr.ownFormats; show = l: map (j: [ j.name (map (sp: [ sp.implementation sp.negate sp.fields.value ]) j.specifications) ]) (builtins.sort (a: b: a.name < b.name) l); in [ (show f.radarr) (show f.sonarr) (map (pr: [ pr.name pr.type pr.service ]) (builtins.fromJSON (builtins.unsafeDiscardStringContext (builtins.readFile y.indehome.recyclarr.settingsFile))).resource_providers) (builtins.elem "L+ /var/lib/recyclarr/settings.yml - - - - ${y.indehome.recyclarr.settingsFile}" y.systemd.tmpfiles.rules) ]' 2>/dev/null || echo MISSING)
want='[[["Audio: English",[["LanguageSpecification",false,1]]],["Audio: Hindi",[["LanguageSpecification",false,26]]],["Language: Not English or Original",[["LanguageSpecification",true,1],["LanguageSpecification",true,-2]]],["Language: Not Hindi or Original",[["LanguageSpecification",true,26],["LanguageSpecification",true,-2]]],["Resolution: 1080p",[["ResolutionSpecification",false,1080]]],["Resolution: 480p",[["ResolutionSpecification",false,480]]],["Resolution: 576p",[["ResolutionSpecification",false,576]]],["Resolution: 720p",[["ResolutionSpecification",false,720]]]],[["Audio: English",[["LanguageSpecification",false,1]]],["Audio: Hindi",[["LanguageSpecification",false,27]]],["Language: Not English or Original",[["LanguageSpecification",true,1],["LanguageSpecification",true,-2]]],["Language: Not Hindi or Original",[["LanguageSpecification",true,27],["LanguageSpecification",true,-2]]],["Resolution: 1080p",[["ResolutionSpecification",false,1080]]],["Resolution: 480p",[["ResolutionSpecification",false,480]]],["Resolution: 576p",[["ResolutionSpecification",false,576]]],["Resolution: 720p",[["ResolutionSpecification",false,720]]]],[["indehome-radarr","custom-formats","radarr"],["indehome-sonarr","custom-formats","sonarr"]],true]'
if [ "$v" = "$want" ]; then echo "ok   recyclarr: own formats in settings.yml's providers"; else echo "FAIL recyclarr own formats = $v"; r=1; fi
ychk '[ s.radarr.radarr.api_key s.sonarr.sonarr.api_key ]' '[{"_secret":"/run/secrets/radarr_api_key"},{"_secret":"/run/secrets/sonarr_api_key"}]'

# The rendered declarations: declared values, secrets only as /run/secrets paths.
dchk() { v=$(nix eval --json "$c.systemd.services.$1-setup.restartTriggers" --apply "l: let all = builtins.fromJSON (builtins.readFile (builtins.head l)); d = all.$1; in $2" 2>/dev/null || echo MISSING); if [ "$v" = "$3" ]; then echo "ok   $1 declaration: $2"; else echo "FAIL $1 declaration: $2 = $v (want $3)"; r=1; fi; }
for a in radarr sonarr; do
  port=$([ $a = radarr ] && echo 7878 || echo 8989)
  dchk $a 'builtins.attrNames all' "[\"$a\"]"
  dchk $a '[ d.url d.apiBase ]' "[\"http://127.0.0.1:$port\",\"/api/v3\"]"
  dchk $a '[ d.apiKeyFile d.login ]' "[\"/run/secrets/${a}_api_key\",{\"passwordFile\":\"/run/secrets/${a}_password\",\"username\":\"admin\"}]"
  dchk $a 'map (c: [ c.name c.implementation c.enable c.priority c.removeCompletedDownloads c.removeFailedDownloads c.secretFields ]) d.downloadClients' \
    '[["qBittorrent","QBittorrent",true,1,true,true,{"password":"/run/secrets/qbittorrent_password"}]]'
  dchk $a 'builtins.filter (n: builtins.match "(.*[Pp]assword.*|.*[Aa]pi[Kk]ey.*)" n != null) (builtins.attrNames (builtins.head d.downloadClients).fields)' '[]'
  # Last in each run: Prowlarr's indexer sync, over the bridge, its key only as a /run/secrets path.
  dchk $a 'd.indexerSync' '{"apiKeyFile":"/run/secrets/prowlarr_api_key","url":"http://127.0.0.1:9696"}'
  dchk $a 'd.mediaManagement.copyUsingHardlinks && !d.mediaManagement.importExtraFiles && !d.mediaManagement.setPermissionsLinux && d.mediaManagement.recycleBin == "" && d.mediaManagement.minimumFreeSpaceWhenImporting == 10240 && d.mediaManagement.downloadPropersAndRepacks == "doNotPrefer"' 'true'
done
dchk radarr '(builtins.head d.downloadClients).fields' '{"host":"192.168.15.1","movieCategory":"movies","port":8080,"useSsl":false,"username":"admin"}'
dchk sonarr '(builtins.head d.downloadClients).fields' '{"host":"192.168.15.1","port":8080,"tvCategory":"tv","useSsl":false,"username":"admin"}'
dchk radarr 'd.rootFolders' '["/srv/media/movies"]'
dchk sonarr 'd.rootFolders' '["/srv/media/tv"]'
dchk radarr 'd.mediaManagement.autoUnmonitorPreviouslyDownloadedMovies' 'true'
dchk sonarr 'd.mediaManagement.autoUnmonitorPreviouslyDownloadedEpisodes' 'true'
dchk radarr 'd.qualityProfileLanguages' '{"English":"Any","Hindi":"Any","Original":"Any"}'
dchk sonarr 'd ? qualityProfileLanguages' 'false'
dchk radarr 'd.naming' '{"movieFolderFormat":"{Movie Title} ({Release Year})","renameMovies":true}'
dchk sonarr 'd.naming' '{"renameEpisodes":true,"seasonFolderFormat":"Season {season}","standardEpisodeFormat":"{Series Title} - S{season:00}E{episode:00} - {Episode Title} {Quality Full}"}'

# Prowlarr: its setup still renders only Prowlarr, now with both applications (full sync).
pchk() { v=$(nix eval --json "$c.systemd.services.prowlarr-setup.restartTriggers" --apply "l: let all = builtins.fromJSON (builtins.readFile (builtins.head l)); d = all.prowlarr; in $1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   prowlarr declaration: $1"; else echo "FAIL prowlarr declaration: $1 = $v (want $2)"; r=1; fi; }
pchk 'builtins.attrNames all' '["prowlarr"]'
pchk 'd.applications' '[{"fields":{"baseUrl":"http://127.0.0.1:7878","prowlarrUrl":"http://127.0.0.1:9696"},"implementation":"Radarr","name":"Radarr","secretFields":{"apiKey":"/run/secrets/radarr_api_key"},"syncLevel":"fullSync","tags":[]},{"fields":{"baseUrl":"http://127.0.0.1:8989","prowlarrUrl":"http://127.0.0.1:9696"},"implementation":"Sonarr","name":"Sonarr","secretFields":{"apiKey":"/run/secrets/sonarr_api_key"},"syncLevel":"fullSync","tags":[]}]'

chk services.restic.backups.drive.paths '["/home","/var/lib"]'
exit $r
