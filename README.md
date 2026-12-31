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
