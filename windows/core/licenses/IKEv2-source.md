# Raah IKEv2 dependency sources

Raah builds these pinned upstream Go sources into its userspace IKEv2 outbound.

- [go-ipsec at 96f638aa680f4e69cc5d4f55256abccff18665b1](https://github.com/n0madic/go-ipsec/tree/96f638aa680f4e69cc5d4f55256abccff18665b1), MIT.
- [go-tun2net at baecdf85b64da3bcb98d3eb517c88efce0edd359](https://github.com/n0madic/go-tun2net/tree/baecdf85b64da3bcb98d3eb517c88efce0edd359), MIT.
- [RADIUS MS-CHAPv2 helpers at 1006025d24f8fdd5b5ee8b3c15a714e6b24baaab](https://github.com/layeh/radius/tree/1006025d24f8fdd5b5ee8b3c15a714e6b24baaab), MPL-2.0. The source is unmodified and its module checksum is pinned in the main build.

Raah adapts the two MIT modules to Go 1.25.5 and the single SagerNet gVisor stack already included in sing-box. Raah supplies a protected UDP dialer and resolves the gateway through the configured sing-box bootstrap DNS. The integration also requests the gateway's X.509 certificate for EAP, verifies the PSK responder identity, omits Diffie-Hellman transforms in the first Child SA negotiation per RFC 7296, and adds unconnected UDP sockets to the tunnel stack.

The standard MIT licenses are in their respective directories. The unmodified RADIUS license is in LICENSE-radius.txt.
