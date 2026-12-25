# Photo Sorter: free photo culling app for Mac

Photo Sorter is a free, open source photo culling app for photographers on macOS. It copies your memory card, then lets you cull the whole shoot with a swipe: delete, good to go, or needs edit. RAW and JPG versions of a shot are sorted as one photo, and everything runs offline on your Mac.

![Culling a photo shoot with swipes in Photo Sorter on a Mac](docs/sorting.jpg)

## How to cull photos on your Mac

The app takes you from a full memory card to three sorted folders:

1. Copies the card to `Pictures/Photo Sorter` and checks every copy. Nothing on the card is changed.
2. Shows one photo at a time. JPG and RAW files of the same shot are treated as one photo.
3. Moves your choices into folders:

| Choice | Swipe | Key | What moves | Folder |
|---|---|---|---|---|
| Delete | left | D | JPG and RAW, at once | `to delete` |
| Good to go | right | G | JPG only, when you press Move JPGs | `ready to send` |
| Needs edit | up | E | RAW only, when you press Move Raw Files | `to edit` |
| Undo | down | U | everything goes back | |

Swipes work with a trackpad or by dragging with a mouse. Z or a double-click shows full size. Space plays a slideshow. The strip on the right shows upcoming photos and outlines shots that look alike. You can go through any group again and change your mind.

## Does it delete photos from my card or Mac?

No. Photo Sorter only copies and moves files:

- The app never erases a photo. "Delete" moves it to a folder. You empty that folder yourself in Finder.
- It never overwrites a file.
- Between two drives, a file is copied, read back and compared before the original is removed.
- If the app or the Mac stops in the middle of a move, the next start puts the files back.
- Everything stays on your Mac. The app has no network code, no account and no tracking.

Keep the card until you have a second backup. No software replaces that.

## Download and install

Needs macOS 14 or later, on Apple silicon or Intel.

**Download:** get `Photo-Sorter.zip` from the [latest release](https://github.com/raj-aakash/photo-sorter/releases/latest), open it, and drag Photo Sorter to Applications.

**Or build it yourself** with Apple's free Command Line Tools (`xcode-select --install`):

```bash
zsh scripts/build.sh
```

Then drag `build/Photo Sorter.app` to Applications.

A downloaded copy is not notarized by Apple, so macOS warns you the first time. Open System Settings, Privacy & Security, and choose Open Anyway. A copy you build yourself has no such warning.

## Windows version: testers wanted

A Windows version is planned. If you are a photographer with a Windows PC and want to try early builds, [open an issue](https://github.com/raj-aakash/photo-sorter/issues/new) and say which camera, card reader and Windows version you use. Test only with copies of your photos.

## Supported RAW files and limits

- JPG, HEIC, PNG, TIFF and the RAW formats macOS can read are shown, including Nikon NEF, Canon CR3, Sony ARW and Adobe DNG. Support depends on the camera model, so check [Apple's camera list](https://support.apple.com/en-us/122868).
- Videos and sound are copied from the card but not sorted.
- Photos with the same name in the same folder, such as `A.HEIC` and `A.JPG`, count as one photo.
- If you sort directly on a FAT32 card and then change time zone, choices that were not moved yet may be forgotten. The files stay where they are. Copying the card first avoids this.

## Tests

```bash
zsh scripts/test.sh
```

This uses made-up files only. It covers random use, sudden kills in the middle of moves, drives pulled out or swapped, hostile cards, damaged data, and key and trackpad input. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). Made by Aakash Raj.
