# Privacy in LumaLeaf Reader

English · [简体中文](PRIVACY.zh-CN.md) · [Reader](README.md)

Reader opens and renders PDFs on your computer. No account is required. Reader sends no usage analytics, document contents, file names or reading history to LumaLeaf.

## Local data

On Windows, close all Reader windows before changing files in `%APPDATA%\LumaLeaf`. This folder is shared across portable and installed copies that use the same Windows profile.

- `recents.json` stores file paths and titles, page counts, reading positions, zoom, favorites, bookmarks and last-use times. Back it up before deleting it. Removing this file clears all of these records, including bookmarks. Your PDFs remain intact. Clearing the recent list in Reader hides entries while preserving their paths, reading positions, favorites and bookmarks.
- `appearance.json` stores interface preferences, update frequency and the time of the last check. Deleting it restores the defaults.
- `window.json` stores the window position, size and maximized state. Delete it to reset the window layout.

Other people with access to this Windows profile can read these files. Avoid sharing them in bug reports.

## Network access

Update checks are manual by default. Daily or weekly checks at startup are optional. Choose manual again to turn them off. The portable v0.2.0 release has no in-app updater.

A check requests `latest.json` from GitHub Releases over HTTPS. GitHub and its delivery service see normal request information such as your IP address. Downloads require your action and use a temporary folder. Reader verifies the size and SHA-256 before offering to save the ZIP or launch the installer. You can keep reading offline.
