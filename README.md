# Tactical-RMM for Saltbox
This script will install tactical-rmm and utilize the certs already created by Traefik and pass the traffic over to nginx.

# Install
Run the install.sh file 

```sudo bash install.sh```

The script will grab the domain, username, and password for your system from /srv/git/saltbox/accounts.yml

It then copies your domain certificate from /opt/traefik/acme.json for nginx to use.

Finally the Tactical-RMM docker containers will be built out.

A cron job runs `trmm-cert-sync` at 2am every day. When Traefik has renewed the certificate, it copies the new one, reloads nginx and restarts mesh-central. The log is at /var/log/trmm-cert-sync.log. To run it by hand:

```sudo trmm-cert-sync yourdomain.com```

Leave CERT_PUB_KEY and CERT_PRIV_KEY blank in the .env file, otherwise nginx goes back to that certificate every time it restarts.

Once the containers are built it will update the mesh-central config file and restart the container.

# The two compose files
Tactical RMM runs from two files in the tactical-rmm folder, and Docker Compose combines them:

* `compose.yaml` is Tactical's own file, unchanged. Every update replaces it, so don't edit it.
* `compose.override.yaml` has only what Saltbox needs: no open ports because Traefik has them, the saltbox network, and the data in /opt/tactical-rmm. Make your own changes here.

Nginx stays between Traefik and Tactical RMM, because Tactical uses it to serve its files and to connect the agents.

# Updates
```sudo tactical_update```

This installs the newest Tactical RMM release. It first downloads Tactical's new compose.yaml and the images, checks that they fit compose.override.yaml, and saves a backup. Nothing is stopped if one of those fails. Then Tactical RMM is down for a few minutes, and the command waits until the sites and the agent connection work again. Don't run it while a backup of the server is running, because Docker can fail to stop containers when the disk is busy.

```
sudo tactical_update 1.6.1      install this release
sudo tactical_update --check    only test the sites and containers
sudo tactical_update --undo     go back to before the last update
```

`--undo` also puts the databases back, so everything that changed since the update is lost. The last 5 updates are kept in tactical-rmm/previous.

# Switching an older install
Older installs have one changed docker-compose.yml, and a `tactical_update` function in .bashrc that no longer works. To switch, without reinstalling:

```
sudo wget -O /usr/local/bin/trmm-backup https://raw.githubusercontent.com/falco1717/tactical-rmm-saltbox/main/backup/trmm-backup.sh
sudo wget -O /usr/local/bin/tactical_update https://raw.githubusercontent.com/falco1717/tactical-rmm-saltbox/main/tactical-rmm/tactical-update.sh
sudo chmod 755 /usr/local/bin/trmm-backup /usr/local/bin/tactical_update
sudo TACTICAL_DIR=/path/to/tactical-rmm-saltbox/tactical-rmm /usr/local/bin/tactical_update
```

Leave out TACTICAL_DIR if the folder is /opt/tacticalrmm/tactical-rmm-saltbox/tactical-rmm. The data stays where it is, and `--undo` brings the old file back. Then:

* Remove the `tactical_update` function from ~/.bashrc, because it is used instead of the new command.
* In /opt/tactical-rmm/mesh_data/config.json, set `tlsOffload` to the address of nginx, 172.50.0.200, and restart trmm-meshcentral. Older installs have dash.yourdomain.com there, and MeshCentral then logs the address of nginx for every visitor.
* In /opt/traefik/rmm.yml, replace `certResolver: google` with `cfdns`, if your Saltbox has no resolver with the name google.

# RustDesk encryption
New installs use a real key pair, and the script prints the key to enter in the RustDesk clients. To see it again:

```sudo cat /opt/rustdesk/id_ed25519.pub```

Older installs used a random phrase as the key. That works, but sessions are not encrypted. Running install.sh again keeps the phrase, because a new key locks out every computer until it has the new key too. To switch, set `SECRET_KEY=_` in rustdesk/.env, run `sudo docker compose up -d` in the rustdesk folder, and enter the key from the command above on every computer.

# Backup
A cron job runs `trmm-backup` at 2:40am every day. It exports the Tactical RMM and MeshCentral databases, keys and settings to one small archive in /opt/tactical-backup and keeps the last 14. The nightly Saltbox backup copies /opt, so it takes the archives along if it runs after 2:40am. The log is at /var/log/trmm-backup.log. To run it by hand:

```sudo trmm-backup /path/to/tactical-rmm-saltbox```

The archives hold passwords and private keys, so only root can read them.

To restore the databases, as root with the containers running:

```
mkdir /root/restore && cd /root/restore
tar -xf /opt/tactical-backup/tactical-DATE.tar
docker stop trmm-backend trmm-websockets trmm-celery trmm-celerybeat trmm-nats trmm-meshcentral
docker exec -i trmm-postgres sh -c 'pg_restore --clean --if-exists --no-owner -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < tactical.pgdump
docker exec -i trmm-mongodb sh -c 'mongorestore --archive --gzip --drop --nsExclude "admin.*" -u "$MONGO_INITDB_ROOT_USERNAME" -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin' < meshcentral.mongo.gz
docker start trmm-meshcentral trmm-nats trmm-backend trmm-websockets trmm-celery trmm-celerybeat
```

On a new server, first unpack files.tar.gz over / (`tar -xzf files.tar.gz -C /`) and start the containers, then restore the databases. If MongoDB refuses the login, use the address after "mongodb" in /opt/tactical-rmm/mesh_data/config.json with `--uri` instead of `-u` and `-p`.

# Linux Agents
By default the linux agents require you to pay for code-signing but thanks to Netvolt's script you can add linux agents without code signing. 
https://github.com/netvolt/LinuxRMM-Script

# Download Script
```wget https://raw.githubusercontent.com/falco1717/tactical-rmm-saltbox/main/linux-agent/rmmagent-linux.sh```

# Make the Script Exectuable
```sudo chmod +x rmmagent-linux.sh```


# Install Agent
To install agent launch the script with this arguement:

```./rmmagent-linux.sh install 'System type' 'Mesh agent' 'API URL' 'Client ID' 'Site ID' 'Auth Key' 'Agent Type'```

The compiling can be quite long, don't panic and wait few minutes... USE THE 'SINGLE QUOTES' IN ALL FIELDS!

The arguments are:

1. System type

  Type of system. Can be 'amd64' 'x86' 'arm64' 'armv6'  

2. Mesh agent

  The url given by mesh for installing new agent.
  Go to mesh.fqdn.com > Add agent > Installation Executable Linux / BSD / macOS > **Select the good system type**
  Copy **ONLY** the URL with the quote.
  
3. API URL

  Your api URL for agent communication usually https://api.yourdomain.com.
  
4. Client ID

  The ID of the client in wich agent will be added.
  Can be view by hovering the name of the client in the dashboard.
  
5. Site ID

  The ID of the site in wich agent will be added.
  Can be view by hovering the name of the site in the dashboard.
  
6. Auth Key

  Authentification key given by dashboard by going to dashboard > Agents > Install agent (Windows) > Select manual and show
  Copy **ONLY** the key after *--auth*.
  
7. Agent Type

  Can be *server* or *workstation* and define the type of agent.
  
# Example
```./rmmagent-linux.sh install 'System type' 'Mesh agent' 'API URL' 'Client ID' 'Site ID' 'Auth Key' 'Agent Type'```
