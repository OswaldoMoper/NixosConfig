# webstack — Declarative Web Hosting Stack

This module centralizes web application deployment on NixOS. It supports pure Nginx hosting, Cloudflare Tunnel hosting or both, with automatic per-application systemd services

This module is only active when `webStack.enable = true`.

## Purpose

- Declarative hosting for Yesod and other web apps
- Eliminate redundant Nginx or cloudflared configurations across multiple hosts.
- Automatic systemd services per app
- Optional ACME certificates (Nginx apps only)
- Safe defaults (SSL, unique ports, unique names, unique domains)

## General Architecture

The module exposes two independent hosting stacks:

### 1. Nginx stack

```Nix
{
  webStack.nginx = {
    enable = true;
    apps = [
    # ... apps ...
    ];
  };
}
```

Features:

- Generate Nginx virtualHosts
- Enable ACME per domain
- Enforce HTTPS
- Create systemd services per app

#### VirtualHosts

For each app:

```Nix
{
  services.nginx.virtualHosts.<domain> = {
    enableACME = true;
    forceSSL = true;
    locations."/" = {
      proxyPass = "http://localhost:<port>";
      proxyWebsockets = true;
      recommendedProxySettings = true;
    };
  };
}
```

`recommendedProxySettings` is set here rather than left to the host, because without it nginx sends
`Host: localhost:<port>` and nothing about the original scheme, so the app is told it was reached
over plain http at a name it does not serve. Two consequences follow, and the second is the one that
bites silently:

- An app that builds absolute URLs from the request — anything relying on a guessed application root
  — emits `http://localhost:<port>` links.
- `aliases` stop meaning anything. The vhost answers on the extra name, but the app cannot tell which
  of its names the visitor typed, so it sends them back to its single canonical one.

It also changes what a request log records: with the header present the app can log the client
address instead of the proxy's. Whether it does is the app's choice, not this module's.

The global `services.nginx.recommendedProxySettings` is left alone. This module sets the option on
the locations it generates and says nothing about vhosts a host writes by hand.

### 2. Cloudflare Tunnel stack

```Nix
{
  webStack.tunnel = {
    enable = true;
    name = "main";
    credentials = "/etc/.cloudflared/uuid.json";
    apps = [
    # ... apps ...
    ];
    useNginx = true | false;
  };
}
```

Features:

- Create a Cloudflare tunnel
- Generate ingress rules per domain
- If `useNginx = true`, Cloudflare -> Nginx -> App
- If `useNginx = false`, Cloudflare -> App
- Don't use ACME (TLS via Cloudflare)
- Create systemd services per app

#### Ingress rules

If `useNginx = true`:

```Nix
{
  <domain> = "http://<domain>";
}
```

If `useNginx = false`:

```Nix
{
  <domain> = "http://localhost:<port>";
}
```

#### SSH Access

This module also allows to expose the SSH service of the host securely through tunnel:

```Nix
{
  webStack.tunnel.ssh = {
    enable = true;
    domain = "ssh.oswaldomoper.com";
    port = 22;
  };
}
```

- **Automatic ingress**: Creates a rule `ssh://localhost:22` on the tunnel.
- **Without ports exposure**: Don't require to allow port 22 on the extern firewall, the traffic travel inside the tunnel.
- **Dependent SSH**: if `tunnel.ssh.enable` is true, `tunnel.enable` must be true.
- **Obligatory Domain**: SSH can't be enable without `tunnel.ssh.domain`
- **Global unicity**: The domain and port of SSH are included on the assertions of duplicate of webStack.

## Options

### Top-level

| Option             | Type    | Default   | Description                                                      |
| ------------------ | ------- | --------- | ---------------------------------------------------------------- |
| `webStack.enable`  | boolean | `false`   | Enable the web hosting stack                                     |
| `webStack.manager` | string  | `"admin"` | System user that runs all app services                           |
| `webStack.email`   | string  | `""`      | Email for ACME certificates and notifications. Must not be empty |

### `webStack.nginx`

| Option         | Type        | Default | Description                            |
| -------------- | ----------- | ------- | -------------------------------------- |
| `nginx.enable` | boolean     | `false` | Enable the Nginx hosting stack         |
| `nginx.apps`   | list of App | `[]`    | Web apps to host via Nginx (with ACME) |
| `nginx.behindCloudflare` | boolean | `false` | Take a visitor's address from `CF-Connecting-IP` when the request comes from one of Cloudflare's ranges; requests from anywhere else keep the address they came from. For a machine whose names reach it through Cloudflare's proxy. Not for a tunnel, whose requests arrive from this machine |

### `webStack.tunnel`

| Option               | Type        | Default  | Description                                                             |
| -------------------- | ----------- | -------- | ----------------------------------------------------------------------- |
| `tunnel.enable`      | boolean     | `false`  | Enable the Cloudflare Tunnel stack                                      |
| `tunnel.name`        | string      | `"main"` | Name of the Cloudflare tunnel                                           |
| `tunnel.credentials` | string      | -        | Path to credentials JSON file (default: `/etc/.cloudflared/uuid.json`)  |
| `tunnel.apps`        | list of App | `[]`     | Web apps to route through the tunnel                                    |
| `tunnel.useNginx`    | boolean     | `false`  | Route tunnel traffic through Nginx instead of directly to the app       |

### `webStack.tunnel.ssh`

| Option              | Type    | Default | Description                                         |
| ------------------- | ------- | ------- | --------------------------------------------------- |
| `tunnel.ssh.enable` | boolean | `false` | Expose the host SSH service through the tunnel      |
| `tunnel.ssh.domain` | string  | `""`    | Public domain for SSH access. Required when enabled |
| `tunnel.ssh.port`   | port    | `22`    | Internal port the SSH service listens on            |

## App Schema

Each app in `nginx.apps` or `tunnel.apps` has:

```Nix
{
  # "managed" (default) or "profile" — see below
  kind = "managed";
  name = "myapp";
  # systemd unit. Defaults to `name` for "managed"; a "profile" app is named by
  # its own module and nothing here can derive it, so say so if tooling needs it
  unit = null;
  domain = "myapp.example.com";
  port = 3000;
  # Derivation OR flake input. Required for "managed", unused for "profile"
  package = inputs.myapp;
  # Optional binary override
  binaryName = "myapp-custom";
  # Non-secret environment variables
  environment = { ... };
  # Secrets: a file of KEY=value lines on the target host
  environmentFile = "/run/agenix/myapp-env";
  # Packages added to PATH (bin + sbin)
  path = [ pkgs.git pkgs.curl ];
  # Optional working directory
  workDir = "/var/lib/myapp";
  # Extra command-line arguments
  extraArgs = [ "--verbose" ];
  # null keeps the unit's own UMask
  umask = "0007";
  # Overrides the stand-in for a secret inside run-<host>-vm only: see below
  secrets.myapp-env = { file = ./secrets/myapp-env.age; vmValue = "MYAPP_PGPASS=vmtest"; };
  database = { name = "myapp"; user = "myapp"; provision = true; };
  # Limits per address on some routes: see `rateLimit`
  rateLimit = { };
}
```

| Option | Type | Default | Description |
| --- | --- | --- | --- |
| `umask` | null or string | `null` | `UMask` of the app's unit. Set it on the app that writes into a directory shared with another app, and only as wide as the sharing needs (`0007` keeps everyone outside the group out). A unit hardened with `0077` creates files nobody else can read, so a second app reading the same directory is denied. For `kind = "profile"` it overrides what the app's own module set, and needs `unit` to be set |
| `database.provision` | boolean | `true` | Whether webStack creates the database and role, through `postgresql.ensure`. Set it to `false` when something else already does (a profile app whose module declares `ensureDatabases`, or a second app on the same database): the entry stays because the assertions read it, and two provisioners for one database each rewrite ownership and the role's password on every activation |
| `secrets.<n>.vmValue` | string (optional key) | absent | The only key of `secrets.<n>` that is not agenix's. It is stripped before the rest goes to `age.secrets`, and becomes that secret's stand-in inside `run-<host>-vm`, which cannot decrypt the real ciphertext. It sits next to the secret it stands for so that renaming one renames both |

### `rateLimit`

`rateLimit` is an attribute set of named limits on how often one address may send some requests to the app. Past a limit nginx answers 429 and the app never sees the request.

```Nix
{
  rateLimit = {
    signup = { kind = "mail"; paths = [ "/signup" ]; methods = [ "POST" ]; };
    login = {
      paths = [ "/login" ];
      methods = [ "POST" "PUT" ];
      perMinute = 30;
      burst = 20;
      exempt = [ "203.0.113.7" "198.51.100.0/24" ];
    };
  };
}
```

| Option | Type | Default | Description |
| --- | --- | --- | --- |
| `kind` | null or `"login"` or `"mail"` | `null` | Fills `perMinute` and `burst` unless they are set: `"login"` is 30 and 20, for routes that sign in; `"mail"` is 1 and 3, for routes that send an email. Null leaves both to be set |
| `paths` | list of string | - | Routes to limit, each starting with `/` |
| `methods` | non-empty list of `GET`, `HEAD`, `POST`, `PUT`, `PATCH`, `DELETE`, `OPTIONS` | - | Methods counted; any other method on these routes passes uncounted |
| `perMinute` | positive integer | from `kind` | Requests one address may send to one route per minute, once its burst is spent |
| `burst` | unsigned integer | from `kind` | Requests beyond that rate served at once, before the next one is refused |
| `exempt` | list of string | `[]` | Addresses or CIDR ranges this limit never counts |

What a name, a route and its paths may hold is checked at evaluation; see Validations.

How it renders in nginx, per limit:

- A `map` on `$request_method` yields `$binary_remote_addr` for the limit's methods and an empty string for any other, and nginx does not count a request whose key is empty.
- With `exempt`, a `geo` block marks the exempt addresses and a second `map` turns their key into the empty string too.
- One `limit_req_zone` (1 MB, `rate=<perMinute>r/m`) per route, named `<app>-<limit>-<index>`, so each route keeps its own counter per address.
- One `location` per route, matching `~ ^<path>/?$` (the route itself, with or without a trailing slash; a route that merely starts with the same text is not limited). It proxies to `127.0.0.1:<port>` with `limit_req zone=<zone> burst=<burst> nodelay` and `limit_req_status 429`. For `kind = "profile"` these locations are merged onto the vhost the app's own module built.

The address is the one nginx sees: behind a proxy it is the proxy's unless nginx is told to trust the proxy's header (`nginx.behindCloudflare` does that for Cloudflare), and behind a tunnel every visitor shares one counter.

### `unit`, and why it is not derived

For `kind = "managed"` the unit is the one webStack generates, so it is `name` and nothing needs saying.

For `kind = "profile"` the app's own module owns the unit, and the two names need not match: an app declared as `MoperApp` runs as `moperapp`. Lowercasing and hoping is not a rule, so anything that has to reach a profile app's unit reads this field:

| Consumer | What it does without it |
| --- | --- |
| [`run-<host>-local`](../scripts/run-local.md) | skips the app, saying so |
| The deploy gate's [`verify`](../scripts/guards.md) step | **never checks that the app came up** — it passes while the app is dead |

The second is why leaving it null is not free on a host that serves a profile app. Everywhere else it is inert.

### `webStack.nginx.redirects`

Domains that only send visitors somewhere else, as `domain -> target`:

```Nix
webStack.nginx.redirects = {
  "old.example.com" = "https://new.example.com";
};
```

Each one becomes a virtualHost with ACME and TLS that returns a 301 — a redirect still needs a certificate, because the browser completes the handshake before it ever sees the 30x.

They **count towards the global domain uniqueness assertions**, so a redirect and an app cannot claim the same name. That is the point: it is the same namespace.

### `kind`: two shapes of app

| | `"managed"` (default) | `"profile"` |
| --- | --- | --- |
| Systemd unit | webStack generates it | the app's own module |
| nginx virtualHost | webStack generates it | the app's own module |
| Cloudflare tunnel ingress | webStack | **webStack** |
| Firewall, ACME email | webStack | **webStack** |
| Uniqueness assertions | webStack | **webStack** |
| `package` | required | unused |

Use `"managed"` for a single-binary app: give it a package and some environment and
webStack does the rest. Use `"profile"` for an app that ships its own NixOS module
with a `services.<app>.profile` interface — it owns its unit, its vhost, its secrets
and its database wiring, and webStack contributes only the edge it does not own.

The point of listing a `"profile"` app here at all is the last three rows: without an
entry, a port or domain collision between it and anything else on the host goes
unnoticed until deployment. With one, it fails during evaluation.

```Nix
{
  webStack.nginx.apps = [
    { name = "blog"; domain = "example.com"; port = 2001; package = inputs.blog; }
    { kind = "profile"; name = "example2"; domain = "example2.org"; port = 3003; }
  ];
  services.example2.profile = lib.mkMerge [
    config.webStack.profiles.example2
    { mode = "production"; }
  ];
}
```

### `profiles`: configure the app, do not restate it

A `"profile"` app used to be declared twice — once in `nginx.apps` for the assertions
and the TLS layer, once in `services.<app>.profile` for everything real — with the
domain, the port and the ACME email written out on both sides and kept in step by
hand. `webStack.profiles.<name>` is the first side handing the second what it already
knows: `enable`, `serverName`, `ports.backend` and `acmeEmail`.

| | comes from | |
| --- | --- | --- |
| `enable` | the entry existing | derived |
| `serverName` | `domain` | derived |
| `ports.backend` | `port` | derived |
| `acmeEmail` | `webStack.email` | derived |
| `mode`, secrets, database, everything app-specific | the host | stated once |

The host still names **where** the settings go, because nothing can turn `MoperApp`
into `services.moperapp.profile` by rule — the same reason `unit` is stated rather
than derived. What stops being stated is the data.

Two consequences worth knowing before using it:

- **A mismatch is loud.** The app's module has to accept those four under those names.
  If it does not, the host fails to evaluate naming the missing option, instead of
  quietly ignoring half the registry.
- **Redefining a derived value is an error, and that is the point.** Setting
  `serverName` in the host's own block conflicts with the merged definition. Measured:
  `The option 'services.<app>.profile.serverName' has conflicting definition values`.

**Why it exists, in one measured case.** A host reached `mode = "development"` with
`acmeEmail` left at its module's default — a different address than the host's
`webStack.email` — because the value had to be threaded by hand on one profile and was
threaded on the other. Nothing failed: development mode never applies the ACME block,
so the wrong address sat there inert, waiting for the day that host went to production.
Deriving it is what makes that day uneventful.

### Secrets

`environment` is rendered into the systemd unit, which lives world-readable in the nix
store. Anything secret belongs in `environmentFile`, a path on the target host that
systemd reads at start time and that never enters the store:

```Nix
{
  environment = { MYAPP_PGUSER = "myapp"; MYAPP_PGDATABASE = "myapp"; };
  environmentFile = "/run/agenix/myapp-env";   # contains MYAPP_PGPASS=…
}
```

### `database`, and the pair that has to stay in step

`database` declares that the app needs the host's PostgreSQL. The unit wants `postgresql.service` and starts after it, lets the pre-deploy checks confirm the names really reach the app through its environment, and writes the pair into [`postgresql.ensure`](./postgresql.md), which is what actually creates the database and the role and transfers ownership.

`after` alone only orders jobs that are in the same transaction. A switch that changes both PostgreSQL and the app stops what changed, restarts it, and only at the end starts what is stopped, so the app's restart would find PostgreSQL down, fail on every retry and end in `start-limit-hit`. `wants` puts PostgreSQL's start in the app's transaction, and the app waits for it. It is not `requires`: if PostgreSQL fails, the app still starts and retries.

```Nix
{
  database = {
    name = "myapp";
    user = "myapp";
    passwordFile = "/run/agenix/myapp-db-password";
  };
  environmentFile = "/run/agenix/myapp-env";     # contains MYAPP_PGPASS=<the same value>
}
```

`passwordFile` is optional and null leaves the role's password alone, which is what `postgresql.authMode = "trust"` wants. Set it, and the database reconciles the role to that value on every activation.

**The trap is that the same secret has to exist twice** — once where the database reads it, once where the app does. They are separate files because they are read by different things at different times, and setting only one leaves the app sending a password the cluster does not have. That fails as *"the database rejected the app"*, which sends you looking at the wrong half.

### Package Resolution

The module accepts:

- A derivation
- A flake input with .packages.${system}.${name}-wrapper
- Or .packages.${system}.${name}

The wrapper is resolved automatically.

## Watching the names it serves

Where the [`watcher`](./watcher.md) module is imported, every `domain`, alias and redirect of `nginx.apps`, and every name in `nginx.redirects`, is added to `watcher.sites`. It is the same relation as with `postgresql.ensure`: webStack writes into the other module's option, and the host decides whether that module is on.

webStack imports none of the modules it writes into — `watcher`, [`postgresql`](./postgresql.md), [`vm`](./vm.md) and agenix's `age` — and writes into each only where the host imports it, so the module evaluates on its own. The one it cannot do without is `postgresql` once an app declares a `database`, and that is an assertion (see Validations).

## Systemd Services

Each **`managed`** app (of nginx or tunnel) generates a service. `profile` apps do not:
their own module owns the unit.

- Name: `app.name`
- User: `webStack.manager`
- Variables: `app.environment`
- Secrets file: `app.environmentFile`, if set
- Extended PATH: `app.path`
- Working directory: `app.workDir`, if set
- Binary:
  - If `binaryName = ""` -> `${name}-wrapped`
  - If defined -> use this name

```Nix
{
  ExecStart = "${pkg}/bin/${bin} ${escapeShellArgs app.extraArgs}";
  Restart = "always";
  # only when the corresponding option is set
  WorkingDirectory = app.workDir;
  EnvironmentFile = app.environmentFile;
}
```

## Validations

The module enforces, in the order the code checks them:

- The `email` must not be empty
- An app that declares a `database` needs the `postgresql` module imported and `postgresql.enable` set — otherwise nothing would create it and the unit starts and fails to connect, which reads as an app bug
- A `kind = "profile"` app that sets `umask` must also name its `unit`: the unit name cannot be derived from the app name, so the setting would be dropped without a word
- Every app's `database.name` must appear in `services.postgresql.ensureDatabases`. `database.provision = false` is how this fails: the app declares a database and nothing creates it
- Every app's `database.user` must be one of the names in `services.postgresql.ensureUsers`, for the same reason
- Every app with `kind = "managed"` must have a `package`
- There must be at least one app, or SSH enabled through the tunnel
- With `tunnel.enable`, there must be an app in `tunnel.apps` or `tunnel.ssh.enable` set. SSH alone is enough
- With `nginx.enable`, `nginx.apps` must not be empty
- With `tunnel.ssh.enable`, `tunnel.enable` must be on as well
- With `tunnel.ssh.enable`, `tunnel.ssh.domain` must not be empty
- All app ports, and the SSH port when SSH is enabled, must be unique
- Every route in an app's `rateLimit.<name>.paths` must start with `/`
- A route can belong to only one of an app's `rateLimit` entries
- A `rateLimit` name may hold only letters, digits, `_` and `-`
- At most one app may set `default = true`. Either `kind` may take it: `default_server` is a flag nginx puts on each of a virtualHost's listen directives, so it does not matter whether webStack or the app's own module wrote them
- All domains must be unique across app domains, aliases, `nginx.redirects` and the SSH domain. An alias counts because it is a name this machine answers on
- All app names must be unique
- **No virtualHost may list the same `addr:port` twice.** `listen` is a `listOf`, so two definitions **concatenate** rather than override: a `kind = "profile"` app whose own module already serves TLS, given `tls = true` here as well, declares 443 twice over. nginx answers that with `[emerg] a duplicate listen` and does not start — measured — so this assertion turns a machine that comes up without a web server into an evaluation error

These are implemented via Nix assertions.

## Examples

### Cloudflare Tunnel + Nginx Proxy

```nix
{  
  webStack = {
    enable = true;
    email = "admin@example.com";
    manager = "omoper";

    nginx.enable = true;

    tunnel = {
      enable = true;
      name = "main";
      credentials = "/home/omoper/.cloudflared/uuid.json";
      useNginx = true;
      apps = [
        {
          name = "nixTalk";
          domain = "nixtalk.oswaldomoper.com";
          port = 2000;
          package = inputs.nixTalk;
          environment = {
            nixTalk_STATIC = "/home/omoper/nixTalk/static";
            nixTalk_PORT = "2000";
            nixTalk_APPROOT = "https://nixtalk.oswaldomoper.com";
          };
        }
      ];
    };
  };
}
```

### Cloudflare Tunnel

```Nix
{pkgs, ...}: {
  # ... other host configurations ...
  webStack = {
    enable = true;
    email = "admin@example.com";
    manager = "omoper";
    tunnel = {
      credentials = "/home/omoper/.cloudflared/uuid.json";
      name = "main";
      enable = true;
      apps = [
        {
          name = "nixTalk";
          domain = "nixTalk.oswaldomoper.com";
          port = 2000;
          environment = {
            # ... other environment variables ...
            nixTalk_STATIC     = "/home/omoper/nixTalk/static";
            nixTalk_PORT       = "2000";
            nixTalk_UPLOAD     = "/home/omoper/upload";
            nixTalk_APPROOT    = "https://nixTalk.oswaldomoper.com";
            # if your app uses postgres
            nixTalk_PGUSER     = "omoper";
            # Secrets go in environmentFile, never here — `environment` lands in the nix store.
            nixTalk_PGHOST     = "localhost"; # or your dbhost
            nixTalk_PGPORT     = "5432"; # or the port you use
            nixTalk_PGDATABASE = "nixTalk";
            nixTalk_PGPOOLSIZE = "10";
            # ... other environment variables ...
          };
          package = inputs.nixTalk;
        }
      ];
    }
  };
  # ... other host configurations ...
}
```

### Nginx

```Nix
{pkgs, ...}: {
  # ... other host configurations ...
  webStack = {
    enable = true;
    email = "admin@example.com";
    manager = "admin";
    nginx = {
      enable = true;
      apps = [
        {
          name = "myapp";
          domain = "myapp.example.com";
          port = 3000;
          environment = {
            # ... other environment variables ...
            example_STATIC     = "/home/admin/example/static";
            example_UPLOAD     = "/home/admin/upload";
            example_PORT       = "3000";
            example_APPROOT    = "https://myapp.example.com";
            # if your app uses postgres
            example_PGUSER     = "your postgres user";
            # Secrets go in environmentFile, never here — `environment` lands in the nix store.
            example_PGHOST     = "localhost"; # or your dbhost
            example_PGPORT     = "5432"; # or the port you use
            example_PGDATABASE = "your database name";
            example_PGPOOLSIZE = "10";
            # ... other environment variables ...
          };
          package = inputs.myapp;
        }
      ];
    };
  };
  # ... other host configurations ...
}
```

## When to use this module

Use it when:

- You want declarative hosting
- You want automatic systemd services
- You want ACME or Cloudflare Tunnel integration
- You want to avoid repeating configurations across hosts

Do **not** use it for:

- Static-only hosting
- Reverse proxies unrelated to apps
- Docker-based deployments

### `lib.appModules`: one block per app

`profiles` removes the data that used to be written twice. What it cannot remove is the second
*place*: `services.<app>.profile` still has to be assigned somewhere, and so do the app's agenix
secrets, its tmpfiles rules and its redirects. A host ended up spreading one app over four or five
top-level attributes, with nothing to say when one fell behind.

Three of those four are **fixed** option paths, so this module writes them itself from the entry:
`secrets` → `age.secrets`, `directories` → `systemd.tmpfiles.rules`, `redirects` →
`nginx.redirects`.

The fourth is not: `services.<attr>.profile` needs an attribute **name** taken from the entry, and
building an option path out of an option value makes the module system evaluate `config` to learn
which options exist — its own fixpoint, and measured as infinite recursion.

`lib.appModules` lives outside that fixpoint, so it can. The host writes the list once and passes it
to both:

```Nix
let
  apps = [
    { name = "blog"; domain = "example.com"; port = 2001; package = inputs.blog;
      secrets.blog-env.file = ./secrets/blog-env.age;
      directories = [ "d /var/lib/blog 0750 admin users -" ];
      redirects = [ "www.example.com" ]; }

    { kind = "profile"; name = "example2"; unit = "example2"; domain = "example2.org"; port = 3003;
      profile = { attr = "example2";
                  module = inputs.example2.nixosModules.default;
                  settings = { mode = "production"; }; }; }
  ];
in {
  imports = [ ./hardware.nix ] ++ inputs.nixosConfig.lib.appModules apps;
  webStack.nginx.apps = apps;
}
```

`apps` is a plain value, not `config.*`, which is exactly why this works.

**What it deliberately does not absorb:** the account the units run as. That is
`webStack.manager`, one per host and shared by every managed app — a fact about the machine, not
about an app.
