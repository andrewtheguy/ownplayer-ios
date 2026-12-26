# Known limitations

Rare timing cases in sign-out and progress sync that are accepted, not handled:

- **A late response from an earlier session.** A 401 or 400 that arrives for a request made before a sign-out ends the current session, even if it is a new one on another host.
- **A version change between the progress lookup and the audio download.** The audio downloader does not treat a 400 as a version mismatch. It reports a download failure, and the next API request ends the session.
- **Switching episodes twice in quick succession.** Switching from one episode to another saves the outgoing episode's position before the new one loads. Picking a third episode while that save is still in flight cancels it, and the cancelled save is dropped, not queued. The replacement then saves the outgoing episode again, but its player has already been stopped, so the position it writes is zero and that episode restarts from the beginning.
- **Switching episodes while a completion is still being saved.** Switching away from a completed episode skips the save of its position, so it stays completed. That holds only once the server has confirmed the completion. Picking another episode while "Mark as completed" is still in flight saves the outgoing position as not completed, and if that write lands last the episode returns to Continue listening.
- **A save that fails after sign-out.** Only the periodic save is cancelled by sign-out. A save started by a pause, a seek, or marking an episode completed keeps running, and if it then fails for a network reason its position is queued after sign-out cleared the queue. The first successful save after the next sign-in sends it to whichever host is then in use.
- **Progress writes that finish out of order.** A queued write is dated when it fails, not when it was made, so an older write that fails after a newer one was sent is still flushed later.

## P2P (experimental)

- **Relayed connections are slow.** When the app and the server cannot reach each other directly (both behind NATs that do not allow hole punching, or UDP blocked), everything goes through one of n0's public relays, which limit how fast an endpoint may send. Browsing is unaffected; an episode's download can take longer than over a URL (the core logs a warning when the relay is throttling it). A server with a reachable UDP port (`P2P_PORT` plus a firewall rule or port forward) gets direct connections.
- **The server needs n0's public services.** It is found through n0's address lookup and relays; without internet access on both sides, only the Mac app on the server's own network finds it (over mDNS). iOS has no mDNS, so the iOS app cannot use a server that is offline from the internet.
- **After iOS suspends the app, the first requests can fail.** iOS closes a suspended app's sockets, the P2P session's included. Coming back after 30 seconds or more in the background (with nothing playing) starts a new session; a request made in the moment before it is up fails like any network error and works when retried. While audio plays the app is not suspended and the session stays up.
- **Any app on the device can reach the bridge.** The P2P session listens on a loopback port. Another process on the same device can send requests to it, which gets it what the server's URL would: the sign-in. It still needs the password, or the token, to get further.
- **The Mac app asks for local network access.** The system prompt appears the first time P2P is used. Declining it only loses the direct connection to a server on the same network.
