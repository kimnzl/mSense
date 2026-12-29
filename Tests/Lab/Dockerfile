# Build a small x86 initramfs for the two traffic probes. The runtime image
# uses the Docker host architecture, including arm64 on Apple Silicon.
ARG CLIENT_PLATFORM=linux/amd64
FROM --platform=$CLIENT_PLATFORM alpine:3.23 AS clients
RUN apk add --no-cache linux-virt busybox-static busybox-extras socat dnsmasq
COPY client-init /ram/init
RUN set -eu; \
    mkdir -p /ram/bin /ram/lib /ram/dev /ram/proc /ram/sys /ram/usr/lib; \
    cp /bin/busybox.static /ram/bin/busybox; \
    cp /bin/busybox-extras /usr/bin/socat /usr/sbin/dnsmasq /ram/bin/; \
    cp /lib/*.so* /ram/lib/; \
    cp /usr/lib/*.so* /ram/usr/lib/; \
    for name in virtio virtio_ring virtio_pci_modern_dev virtio_pci_legacy_dev virtio_pci failover net_failover virtio_net; do \
        find /lib/modules -name "$name.ko.gz" | while read -r module; do \
            gzip -dc "$module" > "/ram/$name.ko"; \
        done; \
    done; \
    cd /ram; test -s virtio_net.ko; \
    find . | cpio -o -H newc | gzip > /initrd

FROM alpine:3.23
RUN apk add --no-cache qemu-system-x86_64 socat
COPY --from=clients /boot/vmlinuz-virt /kernel
COPY --from=clients /initrd /initrd
COPY run /run-lab
WORKDIR /lab
