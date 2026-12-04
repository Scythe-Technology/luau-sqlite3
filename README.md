# luau-sqlite3

Luau bindings for [SQLite](https://www.sqlite.org/), powered by
[zune](https://github.com/Scythe-Technology/zune).

> The revive of zune 0.5.x SQLite API for zune 0.6.x

## Requirements

- zune 0.6
- System `sqlite3` library

## Installing SQLite

The package looks for `libsqlite3.so`, `libsqlite3.dylib`, or `sqlite3.dll`.
Install the library using your system's package manager.

### Linux

#### Debian / Ubuntu
```sh
sudo apt install libsqlite3-dev
```
#### Arch Linux (also available through AUR helpers such as yay)
```sh
sudo pacman -S sqlite
```

#### Fedora / RHEL / CentOS
```sh
sudo dnf install sqlite-devel
```

#### Alpine
```sh
sudo apk add sqlite-dev
```

#### openSUSE
```sh
sudo zypper install sqlite3-devel
```

#### Void
```sh
sudo xbps-install sqlite-devel
```

#### macOS

```sh
brew install sqlite
```

#### Windows

```powershell
winget install SQLite.SQLite
# or
choco install sqlite
# or
scoop install sqlite
```

### FreeBSD

```sh
sudo pkg install sqlite3
```

---

[**Luau**](https://luau.org) is a trademark of Roblox Corporation.
This is an independent project and is not affiliated with or endorsed by
Roblox or the Luau team.
