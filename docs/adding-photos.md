# Adding photos to the TV Box (English)

The TV shows the photos of one **Google Photos shared album** (for example "TV Box"). Nothing is uploaded to the box: change the album and the TV follows within about 30 minutes.

## Add or remove photos

- **Phone (Google Photos app):** open the photo, tap **⋮ → Add to album → TV Box**. To remove one, open it inside the album and choose **Remove from album**.
- **Computer:** go to [photos.google.com](https://photos.google.com), open the album, click **Add photos**.
- **Family members** can add photos too: in the album, tap **Share** and invite them (they need a Google account).

New photos are shown first; then the slideshow shuffles everything. Each photo stays 10 seconds.

## Fill the album automatically (optional)

Make the album a **live album**: in the Google Photos app, create the album with **Select people & pets** and pick faces. Google adds new matching photos by itself and the TV picks them up.

## Using the remote

| Key | What it does |
|-----|--------------|
| **1** | Photos |
| **2** | Weather |
| **3** | Home (thermostats, door; from Home Assistant) |
| **4** | News (today's headlines) |
| **◀ / ▶** (on photos) | Previous / next photo |
| **▲ / ▼, OK, Back** (on news) | Pick a headline, open it, close it |
| **Channel up / down** | Switch between channels |

## If photos don't appear

- Wait 30 minutes, or restart the box (unplug and replug, or `sudo reboot`).
- The box needs internet. Without it the TV keeps showing photos it already loaded.
- The album must stay shared by link (**Share → Create link**). If you turn the link off, the TV keeps the last list it saw.
