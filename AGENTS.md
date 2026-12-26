- strict no backward compatibility or legacy code no matter what
- make change on sibling project ../s3player, which is the library used by this project, if needed

## Testing

A change here is checked by running the apps against a real server, not only by building them: the iOS app in the Simulator and the Mac app, both on `macvm`.

- **Server.** `../s3player/scripts/dev-stack.sh --p2p`, on this machine, serves the sibling's working tree on `127.0.0.1:8010` against Silo S3 and Postgres with playable episodes, and prints the site password and the P2P endpoint ID. Stop it when done. See `../s3player/AGENTS.md`.
- **Build.** `scripts/mac-ci.sh core simulator smoke macos` pushes this tree, `../s3player` and `../devtools` to macvm and builds there against the local P2P core; `smoke` installs the Debug app on the booted simulator, and the Mac app is left in `build/ci/DerivedData-macos/Build/Products/Release/`.
- **Running things on macvm.** Through the `macsandbox` tmux session, as `../devtools/claude/mac.md` describes. `cliclick` clicks and types into the Simulator and the Mac app, `xcrun simctl io <device> screenshot` and `screencapture -x` show the result. Start the Mac app with `open -n` so it outlives the script.
- **Reaching the server.** Over P2P nothing is needed: the endpoint ID is enough, through the public relay. By URL, forward the port, `ssh -f -N -R 8010:127.0.0.1:8010 macvm`, and use the host `http://localhost:8010`.
- **Signing in without the form.** Launch arguments are read as UserDefaults, and are not stored: `-auth.mode p2p -auth.p2p.serverID <id> -auth.token <token>`, or `-auth.mode url -auth.host http://localhost:8010 -auth.token <token>`, after the bundle id in `xcrun simctl launch --terminate-running-process <device> <bundle id>` (`"iPhone 17"` and `andrewtheguy.s3player.s3player-app.debug` for what `smoke` installs), or after `--args` in `open -n <app>`. The token is the answer of `POST /api/v1/auth/login` with the site password; the P2P session's iroh key needs no argument (the app makes and stores one, `auth.p2p.secretKey`, when there is none); `-auth.playerSessionToken` takes the `session_token` of `POST /api/v1/player/session/claim`, for a launch that restores a player session.
- **Not reachable this way.** The lock screen and Control Center, and iOS suspending the app: those need a real iPhone.
