# Known limitations

Rare cases in sign-out, progress sync and uploads that are accepted, not handled:

- **A late response from an earlier session.** A 401 or 400 that arrives for a request made before a sign-out ends the current session, even if it is a new one on another host.
- **A version change between the progress lookup and the audio download.** The audio downloader does not treat a 400 as a version mismatch. It reports a download failure, and the next API request ends the session.
- **A save answered after signing back in to the same server.** The status sheet's "Last synced" time is cleared at sign-out, and a save the server accepts afterwards is recorded only if the sign-in then has the token and the host the save was sent with. Another server, or another password, does not; neither does any new P2P sign-in, whose bridge address is new at every start. Signing back in to the same server by URL does: a save still pending at sign-out that succeeds after that is recorded, so the time shown is from before the sign-in, until the next save replaces it. That server did accept it.
- **Two uploads whose names differ only in Unicode form.** The server tells upload keys apart by their bytes, but Swift compares strings by canonical equivalence. Two files uploaded in the same second, under names that look the same but are encoded differently (NFC and NFD), are one upload to the app: their rows and a queued position can be mixed up.

## P2P (experimental)

- **Relayed connections are slow.** When the app and the server cannot reach each other directly (both behind NATs that do not allow hole punching, or UDP blocked), everything goes through one of n0's public relays, which limit how fast an endpoint may send. Browsing is unaffected; an episode's download can take longer than over a URL (the core logs a warning when the relay is throttling it). A server with a reachable UDP port (`P2P_PORT` plus a firewall rule or port forward) gets direct connections.
- **The server needs n0's public services.** It is found through n0's address lookup and relays. iOS gives an app no mDNS, so the app cannot find a server on its own network without them, and cannot use one that is offline from the internet.
- **After iOS suspends the app, the first requests can fail.** iOS closes a suspended app's sockets, the P2P session's included. After 30 seconds or more in the background with nothing playing, a new session is started when the app comes back, or when playback is resumed from the lock screen; a request made in the moment before it is up fails like any network error and works when retried. While audio plays the app is not suspended and the session stays up.
- **Any app on the device can reach the bridge.** The P2P session listens on a loopback port. Another process on the same device can send requests to it, which gets it what the server's URL would: the sign-in. It still needs the password, or the token, to get further.
