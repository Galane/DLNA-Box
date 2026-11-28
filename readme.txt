I was just done with media servers that try to be the Swiss Army Knife of everything when the only thing I *want and need* is a super simple box I can connect to my LAN, drop files on, and access them via DLNA to play with the built in capabilities of my Smart TV, tablets, smartphones, and other computers.

They don't need on the fly transcoding, running a bittorrent client, downloading show info, movie posters, or running agents to find new shows or whatever else servers like Open Media Vault, Plex, Jellyfin, Kodi and others can do.

DLNA-BOX is a super low resource use, build it yourself server, running on 64 bit Debian Linux.

Serving media files by DLNA is the only thing it does. Follow the directions in Debian installed in WSL2 on Windows 11 or in Debian installed as the OS on a PC. That creates an ISO which can be put on a USB drive or directly onto a SSD or hard drive using Rufus or Balena Etcher.

Boot from the USB drive and run it live or install it. There are options for using a single drive or two drives. It self configures for SSD and HDD, mixed types or the same. If you do not want a default set of folders for Movies, TV shows etc, you can have it not do that.

Install to a SSD or HDD and on first boot in the target system it expands the filesystem to fill the boot drive and configures the second drive if installed, or sets up the media storage on the boot drive.

If you want more control, it supports creating a master login and users and passwords can be established with disk space quotas along with time constraints so you can give people their own spaces while blocking the kids from watching shows when they should be doing schoolwork.

There are also instructions on how to unlock its internet access in case it needs updating, then lock it down again.

All the instructions, including how to install Debian in WSL2, and prepare it to build the ISO, are included in the zip file along with the build script.