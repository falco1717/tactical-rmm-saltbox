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
