FROM debian:bookworm-slim AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends gcc libc6-dev libcups2-dev libcupsimage2-dev \
 && rm -rf /var/lib/apt/lists/*
COPY filter/rastertotspl.c /src/rastertotspl.c
RUN gcc -O2 -Wall -Wextra -Wno-deprecated-declarations -o /src/rastertotspl /src/rastertotspl.c \
      $(cups-config --image --libs)
COPY filter/langcase.c /src/langcase.c
RUN gcc -O2 -Wall -Wextra -shared -fPIC -o /src/langcase.so /src/langcase.c -ldl

FROM debian:bookworm-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      cups cups-filters cups-client ghostscript poppler-utils \
      avahi-daemon avahi-utils dbus libnss-mdns \
 && rm -rf /var/lib/apt/lists/* \
 # Avahi's process limit breaks it in containers that share the host's user ids.
 && sed -i 's/^rlimit-nproc=/#rlimit-nproc=/' /etc/avahi/avahi-daemon.conf \
 # Logs go to the container log instead of files.
 && sed -i -e 's|^#\?ErrorLog .*|ErrorLog stderr|' \
           -e 's|^#\?AccessLog .*|AccessLog stderr|' \
           -e 's|^#\?PageLog .*|PageLog stderr|' /etc/cups/cups-files.conf \
 && grep -q '^ErrorLog stderr' /etc/cups/cups-files.conf \
 && mkdir -p /opt/nelko /usr/share/ppd/nelko

COPY --from=build /src/rastertotspl /usr/lib/cups/filter/rastertotspl
COPY --from=build /src/langcase.so /opt/nelko/langcase.so
COPY ppd/nelko-pl70e-bt.ppd /usr/share/ppd/nelko/nelko-pl70e-bt.ppd
COPY config/cupsd.conf /opt/nelko/cupsd.conf
COPY test/ /opt/nelko/test/
COPY entrypoint.sh /entrypoint.sh

RUN sed -i 's/\r$//' /entrypoint.sh /opt/nelko/cupsd.conf /usr/share/ppd/nelko/nelko-pl70e-bt.ppd /opt/nelko/test/* \
 && chmod 755 /entrypoint.sh /usr/lib/cups/filter/rastertotspl /opt/nelko/test/*.sh \
 && chown root:root /usr/lib/cups/filter/rastertotspl \
 && cupstestppd -W translations /usr/share/ppd/nelko/nelko-pl70e-bt.ppd \
 # Pristine copy of /etc/cups, used to seed an empty configuration volume.
 && cp -a /etc/cups /opt/nelko/cups-skel

VOLUME /etc/cups
EXPOSE 631
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s \
  CMD lpstat -r | grep -q "is running" || exit 1
ENTRYPOINT ["/entrypoint.sh"]
