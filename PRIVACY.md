# Tiny Music Bar privacy policy

This policy covers Tiny Music Bar on the Mac App Store and MusicBar from GitHub Releases. The app reads the current track from the Music or Spotify app on your Mac and sends playback commands through macOS Automation. You can change that permission in System Settings → Privacy & Security → Automation.

When the live equalizer is enabled, the app analyzes audio from the active player in memory and discards the audio samples. It never saves or uploads the samples. You can select the Simulated style, hide the equalizer, or revoke the app's permission to capture system audio.

## Data on your Mac

The app stores preferences, a list of recent tracks, listening history and cached artwork locally. The History pane lets you turn off listening history and delete existing history. The Recently Played menu has a separate command to clear recent tracks. **Reset All Settings** clears the artwork cache and resets preferences. If you enable song notifications, macOS displays the track information and artwork locally.

## Network requests

- The app can request a cover from Apple or Spotify's image servers to display it on your Mac.
- When Music does not provide a cover, **Look up missing artwork online** can send the song title and artist to Apple's iTunes Search service. You can turn this off under **Settings → General → Privacy**. Choosing **Copy Song Link** for a song in Music can also use this service.
- The direct download can contact GitHub when you check for updates. The Mac App Store edition receives updates through the store.

These services receive ordinary network information, such as the requesting IP address. The app has no account, advertising, analytics, or developer-operated server for listening data. Its stored history and audio samples are not sent to the developer.

## Support

For help with Tiny Music Bar or privacy questions, email [Daniel Villalobos](mailto:daniel.villalobosdel@icloud.com). You can also [report an issue on GitHub](https://github.com/ponytojas/musicbar/issues/new). GitHub reports are public.
