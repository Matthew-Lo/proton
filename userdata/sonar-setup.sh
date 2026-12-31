#!/bin/bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

SONAR_VERSION="24.12.0.100206"
SONAR_DB_PASS="admin123" # Change this before deploying to production

# 1. Kernel & file descriptor limits for Elasticsearch (SonarQube 24.12+)
sudo tee /etc/sysctl.d/99-sonarqube.conf > /dev/null <<'EOT'
vm.max_map_count=524288
fs.file-max=131072
EOT
sudo sysctl --system

sudo tee /etc/security/limits.d/99-sonarqube.conf > /dev/null <<'EOT'
sonar   -   nofile   131072
sonar   -   nproc    8192
EOT

# 2. Install prerequisites and Java 17 (required for SonarQube 24.12)
sudo apt-get update
sudo apt-get install -y \
    curl ca-certificates gnupg lsb-release \
    zip unzip fontconfig openjdk-17-jre-headless

java -version

# 3. Install PostgreSQL 16 (supported by SonarQube 24.12)
sudo install -d /usr/share/keyrings
curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc \
    | sudo gpg --dearmor --yes -o /usr/share/keyrings/postgresql.gpg

echo "deb [signed-by=/usr/share/keyrings/postgresql.gpg] http://apt.postgresql.org/pub/repos/apt $(lsb_release -cs)-pgdg main" \
    | sudo tee /etc/apt/sources.list.d/pgdg.list > /dev/null

sudo apt-get update
sudo apt-get install -y postgresql-16 postgresql-contrib
sudo systemctl enable --now postgresql

# Create SonarQube DB user and database idempotently
sudo -u postgres psql -tc "SELECT 1 FROM pg_roles WHERE rolname='sonar'" | grep -q 1 \
    || sudo -u postgres psql -c "CREATE USER sonar WITH ENCRYPTED PASSWORD '${SONAR_DB_PASS}';"

sudo -u postgres psql -tc "SELECT 1 FROM pg_database WHERE datname='sonarqube'" | grep -q 1 \
    || sudo -u postgres psql -c "CREATE DATABASE sonarqube OWNER sonar;"

sudo -u postgres psql -c "GRANT ALL PRIVILEGES ON DATABASE sonarqube TO sonar;"

# 4. Download and install SonarQube
sudo mkdir -p /tmp/sonarqube-dl
cd /tmp/sonarqube-dl
sudo curl -fSL -o "sonarqube-${SONAR_VERSION}.zip" \
    "https://binaries.sonarsource.com/Distribution/sonarqube/sonarqube-${SONAR_VERSION}.zip"

sudo rm -rf /opt/sonarqube "/opt/sonarqube-${SONAR_VERSION}"
sudo unzip -oq "sonarqube-${SONAR_VERSION}.zip" -d /opt/
sudo mv "/opt/sonarqube-${SONAR_VERSION}" /opt/sonarqube

# Create dedicated system user
getent group sonar >/dev/null || sudo groupadd sonar
id -u sonar >/dev/null 2>&1 || sudo useradd -r -c "SonarQube User" -d /opt/sonarqube -g sonar -s /bin/bash sonar

# Configure SonarQube (bind to localhost since Nginx proxies port 80 -> 9000)
sudo cp /opt/sonarqube/conf/sonar.properties /root/sonar.properties_backup
sudo tee /opt/sonarqube/conf/sonar.properties > /dev/null <<EOT
sonar.jdbc.username=sonar
sonar.jdbc.password=${SONAR_DB_PASS}
sonar.jdbc.url=jdbc:postgresql://localhost:5432/sonarqube
sonar.web.host=127.0.0.1
sonar.web.port=9000
sonar.web.javaAdditionalOpts=-server
sonar.search.javaOpts=-Xmx512m -Xms512m -XX:+HeapDumpOnOutOfMemoryError
sonar.log.level=INFO
sonar.path.logs=logs
EOT

# Set ownership AFTER writing configuration files
sudo chown -R sonar:sonar /opt/sonarqube

# 5. Create systemd service waiting for PostgreSQL
sudo tee /etc/systemd/system/sonarqube.service > /dev/null <<'EOT'
[Unit]
Description=SonarQube service
After=network.target postgresql.service
Requires=postgresql.service

[Service]
Type=forking
ExecStart=/opt/sonarqube/bin/linux-x86-64/sonar.sh start
ExecStop=/opt/sonarqube/bin/linux-x86-64/sonar.sh stop
User=sonar
Group=sonar
Restart=on-failure
RestartSec=10
TimeoutStartSec=120
LimitNOFILE=131072
LimitNPROC=8192

[Install]
WantedBy=multi-user.target
EOT

sudo systemctl daemon-reload
sudo systemctl enable --now sonarqube.service

# 6. Install and configure Nginx reverse proxy
sudo apt-get install -y nginx
sudo rm -f /etc/nginx/sites-enabled/default /etc/nginx/sites-available/default

sudo tee /etc/nginx/sites-available/sonarqube > /dev/null <<'EOT'
server {
    listen 80 default_server;
    server_name _;

    access_log /var/log/nginx/sonar.access.log;
    error_log  /var/log/nginx/sonar.error.log;

    client_max_body_size 64M;
    proxy_buffers 16 64k;
    proxy_buffer_size 128k;

    location / {
        proxy_pass http://127.0.0.1:9000;
        proxy_redirect off;

        proxy_connect_timeout 60s;
        proxy_send_timeout    180s;
        proxy_read_timeout    180s;

        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
EOT

sudo ln -sf /etc/nginx/sites-available/sonarqube /etc/nginx/sites-enabled/sonarqube
sudo nginx -t
sudo systemctl enable --now nginx.service
sudo systemctl reload nginx.service

# Only expose HTTP (80) through UFW; keep 9000 and 9001 local
if command -v ufw >/dev/null 2>&1; then
    sudo ufw allow 80/tcp
fi

echo "Setup complete. SonarQube takes 1-2 minutes on first boot to initialize the database."