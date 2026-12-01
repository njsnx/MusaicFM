# Service icons

The Settings service selector uses complete icons alongside consistent native text labels. No letter crops or reconstructed brand marks are used.

- **Spotify**: unchanged black/white RGB SVG icons from the [official developer icon package](https://developer.spotify.com/images/guidelines/design/2024-spotify-logo-icon.zip), linked by [Spotify’s design guidelines](https://developer.spotify.com/documentation/design). Asset catalog appearance variants select black for light appearance and white for dark appearance. The icon is 22 points, above the documented 21-pixel digital minimum.
- **Last.fm**: unchanged [official Last.fm app icon](https://www.last.fm/static/images/lastfm_avatar_applemusic.b06eb8ad89be.png), advertised as the touch icon by the [Last.fm homepage](https://www.last.fm/). It is displayed at 22 points alongside the Last.fm label.
- **Apple Music**: the installed Music application icon is obtained through `NSWorkspace` and displayed at 22 points. No Apple app icon is bundled in the source repository. The system `music.note` symbol is the fallback when Music cannot be located.

Service names and marks belong to their respective owners.
