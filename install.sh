#!/bin/bash
#Installs DDNS container to add DNS entries into Cloudflare
sb install ddns

# Get the domain, username, and password from the accounts.yml file
domain=$(awk '$1=="user:" {getline; while ($1!="domain:") {getline}; print $2}' /srv/git/saltbox/accounts.yml)
username=$(awk '$1=="user:" {getline; while ($1!="name:") {getline}; print $2}' /srv/git/saltbox/accounts.yml)
password=$(awk '/^user:/ {p=1} p && /^  pass:/ {print $2; exit}' /srv/git/saltbox/accounts.yml)

# Check if the domain, username, or password is empty
if [ -z "$domain" ] || [ -z "$username" ] || [ -z "$password" ]; then
    echo "Domain, username, or password not found in accounts.yml"
    exit 1
fi

# Update values in tactical-rmm .env file
sed -i "s/yourdomain.com/$domain/g" tactical-rmm/.env
sed -i "s/username/$username/g" tactical-rmm/.env
sed -i "s/password/$password/g" tactical-rmm/.env

# Keep the certificate out of the .env file. Nginx would write it over the synced
# certificate every time it starts, which brings an old certificate back.
sed -i -e '/^CERT_PUB_KEY=/d;/^CERT_PRIV_KEY=/d' -e '$a\' tactical-rmm/.env
printf 'CERT_PUB_KEY=\nCERT_PRIV_KEY=\n' >> tactical-rmm/.env
chmod 600 tactical-rmm/.env

# Copies the certificate from Traefik before nginx starts for the first time
install -m 755 cert-sync/trmm-cert-sync.sh /usr/local/bin/trmm-cert-sync
/usr/local/bin/trmm-cert-sync "$domain" || exit 1

echo "Updated values:"
cat tactical-rmm/.env
cat /opt/tactical-rmm/tactical_data/certs/privkey.pem

# Copies Traefik rules over for sub domain forwarding with nginx
cp traefik/rmm.yml /opt/traefik/
sed -i "s/yourdomain.com/$domain/g" /opt/traefik/rmm.yml

# Tactical-rmm docker compose install
docker compose -f tactical-rmm/docker-compose.yml up -d
sleep 40

# Updates mesh_data config.json file domain entries
dashdomain="dash.${domain}"
sed -i "s/172.50.0.200/$dashdomain/g" /opt/tactical-rmm/mesh_data/config.json

# Fix Permissions, only your account can read the data
sudo chown -R $username:$username /opt/tactical-rmm/
sudo chmod -R u+rwX,go-rwx /opt/tactical-rmm/

# Updates Mesh_data config.json file port number
sed -i 's/:4443\b/:443/g' "/opt/tactical-rmm/mesh_data/config.json"

# Updates the certificate every day at 2am. Replaces the job from earlier installs
# instead of adding another one.
cron_job="0 2 * * * /usr/local/bin/trmm-cert-sync $domain >> /var/log/trmm-cert-sync.log 2>&1"
(crontab -l 2>/dev/null | grep -v -e 'label=certsync=true' -e 'trmm-cert-sync'; echo "$cron_job") | crontab -

# Removes the certificate containers from earlier installs
old_containers=$(docker ps -aq --filter "label=certsync=true"; docker ps -aq --filter "label=com.docker.compose.project=cert-dumper")
[ -n "$old_containers" ] && docker rm -f $old_containers

# Restarts mesh central container
docker restart trmm-meshcentral

# Function to add tactical_update function to .bashrc
add_tactical_update_to_bashrc() {
    local BASHRC_FILE="/home/$username/.bashrc"

    # Check if the .bashrc file exists for the user
    if [ ! -f "$BASHRC_FILE" ]; then
        echo ".bashrc file not found for user $username"
        return 1
    fi

    # Check if the function already exists in .bashrc
    if grep -q "tactical_update()" "$BASHRC_FILE"; then
        echo "tactical_update function already exists in .bashrc"
        return 0
    fi

    # Append the tactical_update function to .bashrc
    cat <<'EOF' >> "$BASHRC_FILE"

# Tactical updates #
tactical_update() {
    local DIR="/opt/tacticalrmm/tactical-rmm-saltbox/tactical-rmm"

    # Check if the directory exists, if not create it
    if [ ! -d "$DIR" ]; then
        echo "Directory not found! Creating directory..."
        sudo mkdir -p "$DIR" || { echo "Failed to create directory"; return 1; }
    fi

    cd "$DIR" || { echo "Failed to navigate to directory"; return 1; }

    # Check if docker-compose.yml exists before attempting to move it
    if [ -f docker-compose.yml ]; then
        sudo mv docker-compose.yml docker-compose.yml.old || { echo "Failed to move docker-compose.yml"; return 1; }
    else
        echo "docker-compose.yml not found!"
    fi

    # Download the correct docker-compose.yml file
    sudo wget https://raw.githubusercontent.com/falco1717/tactical-rmm-saltbox/main/tactical-rmm/docker-compose.yml -O docker-compose.yml || { echo "Failed to download docker-compose.yml"; return 1; }

    # Pull the latest Docker images
    sudo docker compose pull || { echo "docker compose pull failed"; return 1; }

    # Shut down the current Docker containers
    sudo docker compose down || { echo "docker compose down failed"; return 1; }

    # Start the new Docker containers and remove orphan containers
    sudo docker compose up -d --remove-orphans || { echo "docker compose up failed"; return 1; }
}
EOF

    echo "Added tactical_update function to $BASHRC_FILE"
}

# Call the function to add tactical_update to .bashrc
add_tactical_update_to_bashrc

# RustDesk signs each computer's identity with the key pair in /opt/rustdesk, and sessions
# are only encrypted when clients can check that signature. "_" tells it to use the pair,
# and to create one on the first start. A phrase as the key works, but without encryption.
# A server that already runs keeps its key: a new one locks out every computer that was
# set up with the old one.
RUSTDESK_KEY=$(docker inspect hbbs --format '{{join .Config.Cmd " "}}' 2>/dev/null | sed -n 's/.*-k \([^ ]*\).*/\1/p')
if [ -n "$RUSTDESK_KEY" ]; then
    echo "SECRET_KEY=$RUSTDESK_KEY" > rustdesk/.env
elif [ ! -s rustdesk/.env ]; then
    echo "SECRET_KEY=_" > rustdesk/.env
fi
chmod 600 rustdesk/.env

#Install rustdesk Containers
docker compose -f rustdesk/docker-compose.yml up -d

# Exports the databases every day at 2:40am, before the nightly Saltbox backup of /opt
install -m 755 backup/trmm-backup.sh /usr/local/bin/trmm-backup
backup_job="40 2 * * * /usr/local/bin/trmm-backup $(pwd) >> /var/log/trmm-backup.log 2>&1"
(crontab -l 2>/dev/null | grep -v 'trmm-backup'; echo "$backup_job") | crontab -

# Shows the key to enter in the RustDesk clients
if grep -qx 'SECRET_KEY=_' rustdesk/.env; then
    for _ in $(seq 30); do [ -s /opt/rustdesk/id_ed25519.pub ] && break; sleep 1; done
    echo "RustDesk key for the clients: $(cat /opt/rustdesk/id_ed25519.pub)"
else
    echo "WARNING: RustDesk uses a phrase as its key, so sessions are NOT encrypted."
    echo "See \"RustDesk encryption\" in the README to switch to a real key."
fi
