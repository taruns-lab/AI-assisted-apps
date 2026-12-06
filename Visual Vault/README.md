# Visual Vault

Visual Vault is an independent macOS media discovery and downloader. Its interface is bundled in the app and displayed in a native AppKit/WebKit window. Provider requests, visual matching, Keychain access, and downloads run locally; the app does not use ChatGPT or Codex at runtime.

## Build and install

Requirements: an Apple Silicon or Intel Mac running macOS 13 or later, and the Swift command line tools.

From this folder run:

    ./tools/package_app.sh

The script creates:

- dist/Visual Vault.app
- dist/Visual Vault macOS.zip

Move the app to /Applications or another folder and open it. The build is ad-hoc signed for local use, not notarized for distribution. If macOS blocks the first launch, control-click the app and choose **Open**. No package manager or runtime server is required.

To run the debug executable while developing:

    swift run

## Search sources

The provider interface in Providers.swift is modular; add a MediaProvider implementation and register it in ProviderRegistry to add a source.

| Source | Media | Key | Notes |
| --- | --- | --- | --- |
| Wikimedia Commons | Images, illustrations, video files | No | Uses the Commons MediaWiki API and returns source license metadata where available. |
| Openverse | Openly licensed images and illustrations | No for normal anonymous use | API throttling and pagination limits apply. Result license and creator fields come from its index. |
| NASA Image and Video Library | NASA images and video | No | Video download options come from NASA asset manifests. Check individual NASA item usage notes and credits. |
| Unsplash | Photos | Free developer key | Demo applications are rate limited. Results are hotlinked as required; the API download tracking endpoint is called before a user download. |
| Pexels | Photos and video | Free developer key | Pexels may pause issuance of new keys. Availability and API limits are controlled by Pexels. |
| Pixabay | Photos, illustrations, and video | Free API key | Original image URLs may require API approval; the API has request limits and a 24-hour search cache requirement. |

Get keys from each provider’s developer page and paste them in **Settings → Connected media sources**:

- [Unsplash developers](https://unsplash.com/developers)
- [Pexels API](https://www.pexels.com/api/)
- [Pixabay API documentation](https://pixabay.com/api/docs/)

Keys are stored in the macOS Keychain. Visual Vault makes unauthenticated public-content requests; it does not store provider website passwords or sign-in sessions. Paid accounts, gated downloads, and private libraries must be handled on their original websites.

## Features

- Concurrent search across configured sources and combined results with URL-based duplicate removal.
- Keyword and natural-language query input.
- Optional reference image file or direct image URL. Apple Vision compares the reference locally against returned thumbnails and reranks those results; it is not a provider-side reverse-image lookup.
- Media, dimensions/resolution, orientation, available format, exact returned license, source, and direct-download filters.
- Image preview and video playback, creator/source attribution, source links, and license links.
- Highest available direct file download by default, with provider-supplied quality choices when available.
- Multi-select downloads, progress, cancellation, retry, filename tokens, folder selection, basic file signature checks, and download history.
- Locally stored favourites and search history.

## Local data and privacy

The app stores API keys in the Keychain, settings and native download records in UserDefaults, and favourites, search history, and the visible transfer list in the WebKit local storage for this app. Downloads go to the selected folder (initially ~/Downloads). All network requests go directly to the selected media providers. Reference images selected from disk are used only for local Vision comparison; a reference URL is fetched by the app to the Mac, then compared locally.

## Current limitations

- Search is limited to the listed APIs and the material they index. Search quality, rate limits, API key availability, direct file URLs, and metadata depend on each provider.
- This version does not automate browser login, retain website sessions, access paid content, or perform a global internet reverse-image search. The reference image is used to rerank search results returned by your text query.
- License labels are supplied by source metadata and can be incomplete or stale. Verify terms on the linked source page before commercial use.
- NASA source images and footage can include partner or third-party material; review the NASA source page for credits and restrictions.
- The app is ad-hoc signed and not notarized. The zip contains the source-built .app; it is intended for local installation.

## Source layout

- Sources/VisualVaultApp/NativeApp.swift — AppKit window, JavaScript bridge, native search/settings/download operations.
- Sources/VisualVaultApp/Providers.swift — provider protocol and API adapters.
- Sources/VisualVaultApp/ReferenceMatcher.swift — local Vision feature-print matching.
- Sources/VisualVaultApp/Persistence.swift — local settings, history records, and Keychain helpers.
- Sources/VisualVaultApp/Resources/ — bundled interface assets.
- tools/package_app.sh — release build and .app / .zip packaging.
