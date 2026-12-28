# Skipped community preferences

All domains mapped 175/211 keys (82.9%). macOS mapped 159/176 keys (90.3%). 179 entries, 36 skipped writes.

[Mathias Bynens, .macos](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos) ([MIT](LICENSE-MIT.txt)).

| Line | Domain | Key | Reason | Apple schema |
| --- | --- | --- | --- | --- |
| [69](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L69) | com.apple.LaunchServices | LSQuarantine | Keep download quarantine | not checked |
| [97](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L97) | com.apple.loginwindow | AdminHostInfo | Avoid exposing host details before login | loginwindow |
| [228](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L228) | com.apple.screencapture | location | Requires shell expansion of a user path | not checked |
| [256](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L256) | com.apple.finder | NewWindowTargetPath | Requires a user-specific file URL | not checked |
| [286](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L286) | com.apple.finder | FXEnableExtensionChangeWarning | Keep the extension change warning | not checked |
| [299](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L299) | com.apple.frameworks.diskimages | skip-verify | Keep disk image verification | not checked |
| [300](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L300) | com.apple.frameworks.diskimages | skip-verify-locked | Keep locked image verification | not checked |
| [301](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L301) | com.apple.frameworks.diskimages | skip-verify-remote | Keep remote image verification | not checked |
| [304](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L304) | com.apple.frameworks.diskimages | auto-open-ro-root | Avoid opening read-only images automatically | not checked |
| [305](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L305) | com.apple.frameworks.diskimages | auto-open-rw-root | Avoid opening writable images automatically | not checked |
| [306](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L306) | com.apple.finder | OpenWindowForNewRemovableDisk | Avoid opening removable media automatically | not checked |
| [336](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L336) | com.apple.finder | WarnOnEmptyTrash | Keep the Trash confirmation | finder |
| [339](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L339) | com.apple.NetworkBrowser | BrowseAllInterfaces | Avoid extending AirDrop discovery to other interfaces | not checked |
| [582](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L582) | /.Spotlight-V100/VolumeConfiguration | Exclusions | Volume configuration file outside preferences | not checked |
| [691](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L691) | com.googlecode.iterm2 | PromptOnQuit | Keep the quit confirmation | not checked |
| [698](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L698) | com.apple.TimeMachine | DoNotOfferNewDisksForBackup | Keep backup reminders | not checked |
| [728](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L728) | com.apple.dashboard | devmode | Avoid enabling Dashboard developer mode | not checked |
| [775](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L775) | com.apple.commerce | AutoUpdateRestartRequired | Avoid automatic restarts that could lose unsaved work | not checked |
| [822](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L822) | org.gpgtools.gpgmail | SignNewEmailsByDefault | Keep email signing | not checked |
| [861](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L861) | org.m0k.transmission | UseIncompleteDownloadFolder | Depends on the omitted download directory | not checked |
| [862](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L862) | org.m0k.transmission | IncompleteDownloadFolder | Requires shell expansion of a user path | not checked |
| [868](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L868) | org.m0k.transmission | DownloadAsk | Keep the download confirmation | not checked |
| [869](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L869) | org.m0k.transmission | MagnetOpenAsk | Keep the magnet link confirmation | not checked |
| [875](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L875) | org.m0k.transmission | DeleteOriginalTorrent | Avoid automatic file removal | not checked |
| [880](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L880) | org.m0k.transmission | WarningLegal | Keep the legal warning | not checked |
| [884](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L884) | org.m0k.transmission | BlocklistNew | Depends on the omitted untrusted list | not checked |
| [885](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L885) | org.m0k.transmission | BlocklistURL | Unencrypted third-party blocklist | not checked |
| [886](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L886) | org.m0k.transmission | BlocklistAutoUpdate | Avoid automatic downloads of an untrusted list | not checked |
| [896](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L896) | com.twitter.twitter-mac | AutomaticQuoteSubstitutionEnabled | Excluded third-party client | not checked |
| [899](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L899) | com.twitter.twitter-mac | MenuItemBehavior | Excluded third-party client | not checked |
| [902](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L902) | com.twitter.twitter-mac | ShowDevelopMenu | Excluded third-party client | not checked |
| [905](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L905) | com.twitter.twitter-mac | openLinksInBackground | Excluded third-party client | not checked |
| [908](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L908) | com.twitter.twitter-mac | ESCClosesComposeWindow | Excluded third-party client | not checked |
| [911](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L911) | com.twitter.twitter-mac | ShowFullNames | Excluded third-party client | not checked |
| [914](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L914) | com.twitter.twitter-mac | HideInBackground | Excluded third-party client | not checked |
| [921](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos#L921) | com.tapbots.TweetbotMac | OpenURLsDirectly | Avoid bypassing link redirects | not checked |
