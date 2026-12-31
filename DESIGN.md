# Wallpaper Browser

## Structure

The app is a native macOS browser for a private wallpaper library and authenticated Steam Workshop content. SwiftUI, AppKit, the system font and SF Symbols remain the UI stack.

The layout and the default Dark theme follow the current Wallpaper Engine for Windows. Only its arrangement and behavior are a reference; its icons, images and code are never copied.

- **Installed:** the local library grid, search, sorting, filters, multiple selection, and the playlist with local imports below it.
- **Discover:** rows of approved, trending, seasonal and per-tag wallpapers. Arrows page a row, and **More** opens Workshop with the same filter. Rows load one at a time and follow the allowed ages.
- **Workshop:** server-backed search, sorting and paging, with a filter column for features, type, age, resolution and genre. Everyone-only is the initial and reset age setting; filter choices persist.
- **Inspector:** the selected wallpaper's preview and actions, then its own properties, playback speed, alignment, flip, image filter, colors and presets. Every change shows on the desktop at once and is remembered per wallpaper.
- **Free** alignment adds horizontal, vertical and zoom sliders. Display profiles keep which wallpaper and alignment every display has.
- One strip above the grid reports progress and failures. A failure stays until it is dismissed or something else happens.
- **Displays** and **Settings** open over the window from the top right. The Steam account is in the title bar.

The default content size is 1240 × 820 points. The 320-point inspector is shown from 900 points of width; narrower windows open the same details in a sheet.

A saved Steam session signs in at launch. When Steam cannot be reached it keeps trying with growing pauses; a refused session is tried three times in total. Signing out, or cancelling a sign-in, turns this off.

## Visual language

`WallpaperBrowserComponents.swift` owns the shared colors and small reusable views.

| Role | Value |
| --- | --- |
| Background | `#222222` |
| Surface and borders | `#3C3C3C` |
| Raised surface | `#4C4C4C` |
| Fields | `#090909` |
| Main text | `#EFEFEF` |
| Secondary text | `#CFCFCF` |
| Accent | `#4183F5` |
| Warning | `#F0B27A` |

Use 25-point semibold screen headings, 20-point inspector titles, 12–13-point controls and 10–12-point secondary metadata. Main content gutters are 20–24 points. Thumbnails and controls have 6–7-point corners; selection uses a thin accent outline. Images carry the visual emphasis. Do not add decorative cards, gradients, new fonts or icon libraries.

Keep accessible names on icon-only navigation and buttons. Preserve keyboard activation, visible focus, multiple selection and readable text at the minimum window size. English and Korean UI strings belong in the existing localization tables.

## Interaction

Selecting a supported installed item requests immediate application. A new Workshop item uses **Download & Apply**: explicit download completion, storage validation, existing-copy linking or safe library import, support assessment, then playback. No extra Workshop import button is required. Local copied-folder imports retain their explicit selection and copy operation.

There is no separate Downloads tab. Workshop shows download and preparation progress; Installed owns completed-item management. Removing a library item also removes its completed download and playback caches, without touching source files or account data.

Required scene rendering finishes before Download & Apply replaces the current wallpaper. Fresh render caches are reused. Shared renders may finish caching after cancellation, but cannot apply a cancelled selection.

The selected image is a preview, not proof that the project can play. Download completion, playback request and content readiness are distinct. Unsupported content remains available for inspection or conversion without stopping the current wallpaper. Preparing replacement windows must not discard working windows before the replacement is ready.

Use only real metadata and loaded files. Show empty, disconnected, loading, failure, unsupported and retry states rather than sample content. No creator artwork or Wallpaper Engine runtime assets are bundled for decoration.

## References

- [Wallpaper Engine in-app Workshop browser announcement](https://steamstore-a.akamaihd.net/news/externalpost/steam_community_announcements/75836429537697378): search, type/tags, sort, pagination and creator-provided preview video.
- [Wallpaper Engine discovery announcement](https://steamstore-a.akamaihd.net/news/externalpost/steam_community_announcements/2431262783620571352): genre, keyword and creator discovery.
- [Developer discussion of selection and application](https://steamcommunity.com/app/431960/discussions/0/3030299766084114308/): historical explanation of loading properties and applying a wallpaper.
- [Eagle](https://eagle.cool/): separation of navigation, image grid and inspector.
- [Wallper](https://www.wallper.app/): image-led wallpaper browsing with a small primary navigation surface.

The Wallpaper Engine screenshots referenced above are historical Windows UI, not evidence of current-version behavior. Download-completion auto-application is this app's interaction contract; it is not presented as a verified universal behavior of the original app.
