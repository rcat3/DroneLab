# Mumble server

A [Mumble](https://www.mumble.info) voice server for the [comms](../../docs/features/comms.md), run with Docker.  Mumble is open source, uses the Opus codec, and has push-to-talk built in.  People can join from the Mumble app on a computer or from Mumla on Android.

## Running it

On the machine that will host it, with Docker and Docker Compose installed:

```
cp .env.example .env
chmod 600 .env
# fill in both passwords, e.g. with: openssl rand -base64 18
mkdir data
docker compose up -d
docker logs mumble-server
```

The server listens on port 64738, TCP and UDP.  Its database, its certificate and the config it writes from the settings in `docker-compose.yml` are kept in `data/`.  It starts again after a reboot.  `docker compose down` stops it.

To join, give the app the host's address, port 64738, any username and the server password.  The server makes its own certificate, so each app warns about it the first time.  Accept it.

## On a Raspberry Pi

A Raspberry Pi 4 or 5 on 64-bit Raspberry Pi OS (Debian 13, "trixie") runs it well: the server needs little, and the image is built for the Pi's processor.  Give the Pi a fixed address first (a reservation in the router is the easy way), so the address people use doesn't change.

**With Docker**

```
sudo apt install -y docker.io docker-compose
sudo usermod -aG docker $USER
```

Log out and back in, so the group counts.  Then copy this folder (`docker-compose.yml` and `.env.example`) to the Pi, and follow [Running it](#running-it).  To update the server later: `docker compose pull`, then `docker compose up -d`.

**Without Docker**

Raspberry Pi OS has the server as a package, which runs as a normal service:

```
sudo apt install -y mumble-server
sudo dpkg-reconfigure mumble-server
```

The second command asks whether to start at boot (yes) and for the admin (`SuperUser`) password.  If you skip it, the package makes a random one and writes it to the system log (`journalctl -u mumble-server`).  The settings are in `/etc/mumble/mumble-server.ini`, which only root can read.  This sets the same ones as the Docker setup, and makes a server password for people to join with (it prints it at the end: note it down):

```
PW=$(openssl rand -base64 18)
sudo sed -i \
  -e 's|^welcometext=.*|welcometext="DroneLab comm channel"|' \
  -e "s|^serverpassword=.*|serverpassword=$PW|" \
  -e 's|^users=100|users=20|' \
  -e 's|^;opusthreshold=0|opusthreshold=0|' \
  -e 's|^;username=.*|username=.+|' \
  -e 's|^;registerName=.*|registerName=DroneLab Comms|' \
  /etc/mumble/mumble-server.ini
echo "server password: $PW"
sudo systemctl restart mumble-server
```

Those lines are in the file as the package ships it: if a line isn't changed, look for it in the file and set it by hand.  The meaning of each is under [Settings](#settings), which lists them by their Docker names.  `systemctl status mumble-server` shows that it's running, and the app joins as above.  Its data is in `/var/lib/mumble-server/`.  Updates come with the system's.

Run one or the other, not both: they use the same port.  To check from another computer, join with the Mumble app, or look at the Pi's port: `nc -zv <the Pi's address> 64738`.

## From outside the house

Forward TCP and UDP port 64738 on the router to the host, and give people the router's public address or a dynamic DNS name.  Use a long server password before you do.

## Settings

- `MUMBLE_CONFIG_USERS`: how many people can be on at once.
- `MUMBLE_CONFIG_OPUSTHRESHOLD`: `0` makes everyone use Opus.
- `MUMBLE_CONFIG_REGISTERNAME`: the server's name, shown on its top channel.
- `MUMBLE_CONFIG_USERNAME`: which names it takes, as a regular expression.  `.+` takes any, ⬡ and accented letters included; Mumble's own default takes plain ASCII only, and the app says so when a server turns a name away.

Any other server setting can be given as `MUMBLE_CONFIG_` and its name.  To make channels or change permissions, log in from a Mumble app as `SuperUser` with the admin password.
