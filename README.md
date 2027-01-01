# Private Notes App for Android/Linux

A single-page WebDAV-based HTML app for note-taking and file-storage that can be hosted with nginx on android/linux.

## Setup

### Prerequisites

* Download and install Termux app on your android from [F-Droid](https://f-droid.org/en/packages/com.termux/). Root-access is NOT required on android.

    ```sh
    https://f-droid.org/en/packages/com.termux/
    ```

* After installing Termux, update its package repository once.

    ```sh
    pkg update
    ```

* Install required packages on Termux.

    ```sh
    pkg install git nginx jq apache2 openssl-tool
    ```

* Package dependency

  * `git` (required) for cloning repo and updating app later.
  * `nginx` (required) for serving the app.
  * `jq` (optional) for storage integrity checking and cleanup.
  * `apache2` (optional) for enabling basic authentication.
  * `openssl-tool` (optional) for enabling encryption.

* This app can be run on a linux server too. The packages required are:
  * common `git nginx jq openssl`
  * debian `apache2-utils`
  * arch `apache`
  * fedora `httpd-tools`

### Installation

* Clone repo using `git`:

    ```sh
    git clone -b lock https://github.com/NelsonSharma/notes.git notes
    ```

* Change dir:

    ```sh
    cd notes
    ```

* Launch the script to see a help message listing the available options:

    ```sh
    ./notes.sh
    ```

* Run the first time setup:

    ```sh
    ./notes.sh setup
    ```

* To start the app, use:

    ```sh
    ./notes.sh start
    ```

* To access the app, use a web-browser to open [http-localhost](http://localhost:8080) or open [https-localhost](https://localhost:8080) (if setup with HTTPS).

    ```sh
    http://localhost:8080
    ```

    ```sh
    https://localhost:8080
    ```

* To gracefully stop the app, use:

    ```sh
    ./notes.sh quit
    ```

* To forcefully stop the app, use:

    ```sh
    ./notes.sh stop
    ```

### Nginx Configuration

* A new `nginx.conf` file be automatically created during setup. You can directly edit the local `nginx.conf` file if required.

* To test changes in the local `nginx.conf`, use:

    ```sh
    ./notes.sh test
    ```

* To reload changes in the local `nginx.conf`, use:

    ```sh
    ./notes.sh reload
    ```

---

## Maintenance

* Change the password of the configured user with:

    ```sh
    ./notes.sh auth
    ```

### Cleanup

* Perform storage integrity checking and cleanup:

    ```sh
    ./notes.sh check
    ```

* It will check the data directory for inconsistencies and interactively clean up invalid metadata, missing references, orphaned files and directories.

### Backup and Migration

* You can create an archive of your data directory (along with the local nginx conf, password file and SSL certificates) using:

    ```sh
    ./notes.sh export backup.tar.gz
    ```

* It will create a `backup.tar.gz` file locally. You can copy or move this file to any other installation and restore using:

    ```sh
    ./notes.sh import backup.tar.gz
    ```

* Remove the archive file afterwards with `rm backup.tar.gz`

* For manual backup, copy the local data folder to preserve all notes, labels and attachments.

### Update and Uninstall

* To update the app, use:

    ```sh
    ./notes.sh update
    ```

* To uninstall the app, remove the app folder using `rm -rf` command.

### Reverse Proxy

* To host this app on the internet with a registered domain, you can use an nginx reverse proxy on your server. Add the following server block to you main nginx config:

    ```sh
    server {
        listen 443 ssl;
        server_name notes.example.com;

        location / {
            proxy_pass http://127.0.0.1:8080;
            proxy_http_version 1.1;
            proxy_request_buffering off;
            proxy_buffering off;
        }
    }
    ```

* The main nginx process (which runs as root) provides reverse proxy. The app's nginx process (which runs as non-root user) is seperate from the main nginx process.

* In such a case, you may want to restict your app to localhost in you app's local `nginx.conf`. This can be done by selecting "localhost" over "all interfaces" during the setup process. Also, you may want to choose HTTP over HTTPS during the setup process to avoid generating self-signed SSL certificate.

### Troubleshoot

* Check if `http_dav_module` (required) is installed with nginx:

    ```sh
    nginx -V 2>&1 | grep --color -- '--with-http_dav_module'
    ```

* Make sure your `notes.sh` script is executable, give execute permission with:

    ```sh
    chmod +x notes.sh
    ```

* **Note** -  You can have several instances of the app with different names and locations. When using multiple instances simultaneously, make sure to use different ports in the respective `nginx.conf` file. Nginx creates `nginx.pid`, `access.log` and `error.log` for each instance which has its own PID, lock, logs and temporary paths. These instances are independent of each other and separate from system-level Nginx configuration.

---
