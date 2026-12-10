# Flamebaze Installer

Fast, robust standalone installer for Flamebase Firebase-compatible services on Linux and macOS (Apple Silicon & Intel).

## Usage

### Interactive One-Liner (Linux / macOS)
```bash
curl -fsSL https://raw.githubusercontent.com/flamebaze/installer/main/install.sh | sh
```

### Interactive One-Liner (Windows PowerShell)
```powershell
irm https://raw.githubusercontent.com/flamebaze/installer/main/install.ps1 | iex
```

### Unattended Binary Installation
```bash
curl -fsSL https://raw.githubusercontent.com/flamebaze/installer/main/install.sh | sh -s -- \
  --mode binary \
  --services auth,flamestore,storage \
  --yes
```

### Pinned Version with Docker
```bash
curl -fsSL https://raw.githubusercontent.com/flamebaze/installer/main/install.sh | sh -s -- \
  --version v0.1.0 \
  --mode docker \
  --services auth,flamestore,storage,functions \
  --yes
```

### Managing Services & Admins (`flamebaze` CLI)

After installation (in either `binary` or `docker` mode), use the unified `flamebaze` CLI to manage services, view logs, and create admin accounts:

```bash
# Start, stop, restart, or check status (all services or a specific one)
flamebaze start
flamebaze stop storage
flamebaze restart flamestore
flamebaze status
flamebaze logs functions -f

# Manage administrator accounts
flamebaze admin create admin
flamebaze admin list
flamebaze admin reset-password admin
```

Available service names: `console` (`:4000`), `auth` (`:9099`), `flamestore` (`:8080`), `storage` (`:9199`), `functions` (`:5001`).

### Uninstall

Remove binaries and stop/disable systemd services (or Docker containers) while **preserving configuration and data**:

```bash
flamebaze uninstall
```

Or via curl:

```bash
curl -fsSL https://raw.githubusercontent.com/flamebaze/installer/main/install.sh | sh -s -- --uninstall
```

To **completely remove** all config (`/etc/flamebaze`), data (`/var/lib/flamebaze` or Docker volumes), and the `flamebaze` system user:

```bash
flamebaze uninstall --purge
```
