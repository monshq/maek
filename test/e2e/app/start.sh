VERSION=$(cat version)
[ "$VERSION" != broken ] || { echo "cannot start: broken build"; exit 1; }
echo "starting $VERSION"
mkdir -p /tmp/www
touch /srv/app/written 2>/dev/null && writable=yes || writable=no
echo "$VERSION" >> /data/starts
echo "$VERSION|$GREETING|$MODE|$SECRET|uid=$(id -u)|release_writable=$writable|arg=$1" > /tmp/www/index.html
(while sleep 1; do echo "tick $VERSION" >&2; done) &
exec busybox-extras httpd -f -p "127.0.0.1:$PORT" -h /tmp/www
