Go protocol sources derived from [veepin](https://github.com/xen0bit/veepin)
at commit bcac1789f0a7eaa7687b2777d6d6765fb87158e0. See LICENSE for the MIT
license and upstream copyright. The imported packages implement IKEv1,
UDP-encapsulated ESP, L2TP and PPP. RAAH adapted the client to a supplied
packet socket and a userspace IP stack, with AES-CBC ESP transforms selected
directly for the IKEv1 proposals.
RAAH also added initiator-driven IKE and ESP SA renewal over the same socket,
preserving the L2TP/PPP link while replacing the IPsec keys.
