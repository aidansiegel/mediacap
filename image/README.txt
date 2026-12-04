MEDIACAP CARD
===========

This is the data side of the mediacap card. Boot the white 2007 MacBook from the card
(hold Option at the startup chime, pick "EFI Boot") and it opens the mediacap menu.

  Rips/     audio CDs, as FLAC: Rips/Artist/Album (Year)/01 Song.flac
  Images/   data CDs and DVDs, as exact .iso copies (double-click to open on a Mac)
  Burn/     put an .iso or a folder here, then choose "Burn from the card" in the menu
  mediacap.conf   where rips go (card / USB drive / Mac), and online name lookup

While the card system is running it shares this folder on the network: in the Finder,
Go > Connect to Server, smb://mediacap.local/rips . The menu's "Network address"
screen shows the exact address.
