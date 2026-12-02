# Seerr for Windows

An unofficial Windows installer for [Seerr](https://github.com/seerr-team/seerr),
with no Docker and no database server to set up. It installs Seerr as a Windows
service and keeps it up to date on its own.

## Install

Download `Seerr-X.Y.Z-windows-x64-setup.exe` from
[Releases](https://github.com/x3vyx/seerr-windows/releases) and run it. It asks
where to keep the data and which port to use, then opens Seerr in your browser.

The installer is not signed, so SmartScreen warns the first time: click
*More info*, then *Run anyway*.

For an unattended install:

```powershell
Seerr-3.5.2-windows-x64-setup.exe /VERYSILENT /DATADIR="D:\Seerr" /PORT=5055
```

Add `/TASKS=""` to leave automatic updates off.

## What gets installed

```
C:\Program Files\Seerr\
├── app\                 Seerr, reduced to the files it runs from
├── node.exe             the Node.js version Seerr is built for
├── nssm.exe             runs node.exe as a service
├── Register-Seerr.ps1   sets up the service, firewall rule and update task
├── Update-Seerr.ps1     the updater
└── updates\             update log and the downloaded installers

C:\ProgramData\Seerr\    the data folder, or wherever you chose
├── db\                  SQLite database
├── logs\
├── backups\             database and settings from before each update (last 5)
└── settings.json
```

- The service is called `Seerr`. It runs as Local Service, which can write to
  the data folder and nothing else of yours, and restarts if it crashes.
- The port is opened in Windows Firewall so other devices can reach Seerr.
- Uninstalling from *Installed apps* removes all of it except the data folder.

To change the port, run the installer again. To set other
environment variables Seerr reads, such as `HOST` or `TZ`, add them to the
service with `"C:\Program Files\Seerr\nssm.exe" edit Seerr`; updates keep them.

## Automatic updates

**A GitHub Actions workflow** checks every hour for a new Seerr release. When
there is one it builds the installer and runs it through a real update on a
clean Windows machine: a forced failure must roll back, a normal update must
keep the settings, and the result must uninstall and install fresh. The release
is published only if all of that passes.

**The `Seerr Auto Update` scheduled task** runs daily at 04:00, or at the next
boot if the PC was off. When there is a newer release it:

1. Downloads the installer and checks its SHA-256.
2. Stops the service and copies the database and settings to `backups\`.
3. Runs the installer silently and waits for Seerr to report the new version.
4. If Seerr does not come back, restores the backup, reinstalls the previous
   version and skips that release until a newer one appears.

Seerr is down for a minute or two while this happens.

```powershell
# Is an update available? (no admin needed)
powershell -ExecutionPolicy Bypass -File "C:\Program Files\Seerr\Update-Seerr.ps1" -CheckOnly

# Update now (elevated)
Start-ScheduledTask -TaskName "Seerr Auto Update"

# Retry a release that was rolled back (elevated)
powershell -ExecutionPolicy Bypass -File "C:\Program Files\Seerr\Update-Seerr.ps1" -Force
```

The log is `C:\Program Files\Seerr\updates\update.log`. To turn updates off,
untick the option in the installer or run
`Disable-ScheduledTask -TaskName "Seerr Auto Update"` from an elevated shell.

The task runs installers from this repo's releases as SYSTEM, and the checksum
only proves the download is intact. Whoever controls the repo controls the PC.

## How the build works

Seerr is built from its release tag, unmodified, with the Node and pnpm versions
it pins itself. What makes this installer small is the step after that:
`build/stage.mjs` copies only the files Seerr loads at runtime, found by tracing
the compiled server and reading the per-page traces Next.js writes during the
build. A plain copy of `node_modules` is about 190,000 files and 1.2 GB; the
staged app is about 13,500 files and 170 MB, and the installer is 43 MB.

```
build/stage.mjs               picks the files to ship
build/New-Icon.ps1            makes installer/seerr.ico from Seerr's logo
installer/setup.iss           Inno Setup script
installer/Register-Seerr.ps1  service, firewall rule, update task
installer/Update-Seerr.ps1    the updater
installer/nssm.exe            NSSM 2.24-101, 64-bit, from nssm.cc
tests/Test-Install.ps1        what CI runs before publishing
```

To build by hand:

```bash
gh workflow run build.yml                                    # latest Seerr release
gh workflow run build.yml -f seerr_ref=v3.5.2 -f publish=false   # build and test only
gh workflow run build.yml -f seerr_ref=v3.5.2 -f revision=2  # packaging fix, releases v3.5.2-r2
```

## Limitations

- x64 only, SQLite only.
- Not code signed.

## License

MIT, see `LICENSE`. Seerr is MIT licensed by the Seerr Team, and its logo is
theirs. NSSM is public domain.
