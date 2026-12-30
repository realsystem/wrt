/* Server only, public keys only, modern algorithms only.
 * Ed25519 + (ML-KEM-768 hybrid or Curve25519) + ChaCha20-Poly1305. Leaving out
 * RSA, ECDSA and classic DH also removes libtommath from the binary. */
#define DROPBEAR_SMALL_CODE 1

#define DROPBEAR_ED25519 1
#define DROPBEAR_RSA 0
#define DROPBEAR_ECDSA 0
#define DROPBEAR_DSS 0
#define DROPBEAR_SK_KEYS 0

#define DROPBEAR_MLKEM768 1
#define DROPBEAR_CURVE25519 1
#define DROPBEAR_SNTRUP761 0
#define DROPBEAR_ECDH 0
#define DROPBEAR_DH_GROUP14_SHA1 0
#define DROPBEAR_DH_GROUP14_SHA256 0
#define DROPBEAR_DH_GROUP16 0
#define DROPBEAR_DH_GROUP1 0

#define DROPBEAR_CHACHA20POLY1305 1
#define DROPBEAR_AES128 0
#define DROPBEAR_AES256 1
#define DROPBEAR_3DES 0
#define DROPBEAR_ENABLE_CTR_MODE 1
#define DROPBEAR_ENABLE_CBC_MODE 0
#define DROPBEAR_ENABLE_GCM_MODE 0
#define DROPBEAR_SHA1_HMAC 0
#define DROPBEAR_SHA1_96_HMAC 0
#define DROPBEAR_SHA2_256_HMAC 1
#define DROPBEAR_SHA2_512_HMAC 0

#define DROPBEAR_SVR_PASSWORD_AUTH 0
#define DROPBEAR_SVR_PUBKEY_AUTH 1
#define DROPBEAR_SVR_PUBKEY_OPTIONS 0
/* The 2.4 kernel always has users; with 0 every login is refused. */
#define DROPBEAR_SVR_MULTIUSER 1
#define DROPBEAR_SVR_AGENTFWD 0
#define DROPBEAR_SVR_LOCALTCPFWD 0
#define DROPBEAR_SVR_REMOTETCPFWD 0
#define DROPBEAR_SVR_LOCALSTREAMFWD 0
#define DROPBEAR_SVR_REMOTESTREAMFWD 0
#define DROPBEAR_X11FWD 0
#define DROPBEAR_SFTPSERVER 0
#define DO_MOTD 0

/* 8 MB of RAM: do not re-exec (loses shared pages), keep few pending logins. */
#define DROPBEAR_REEXEC 0
#define MAX_UNAUTH_PER_IP 2
#define MAX_UNAUTH_CLIENTS 4
#define MAX_AUTH_TRIES 3
#define DEFAULT_KEEPALIVE 60
#define DEFAULT_PATH "/usr/sbin:/usr/bin:/sbin:/bin"
