"""自签名证书：IP 变化时自动重新生成。"""

import datetime
import ipaddress
import os
import sys

if getattr(sys, 'frozen', False):
    _APP_DIR = os.path.dirname(sys.executable)
else:
    _APP_DIR = os.path.dirname(os.path.abspath(__file__))

# 证书写入用户可写目录（安装到 Program Files 时安装目录不可写）
_USER_DATA = os.path.join(os.environ.get("APPDATA") or os.path.expanduser("~"),
                          "MoVo PC")
CERT_DIR = os.path.join(_USER_DATA, "data")
CERT_FILE = os.path.join(CERT_DIR, "cert.pem")
KEY_FILE = os.path.join(CERT_DIR, "key.pem")


def create(ip_address):
    """生成自签名 SSL 证书，IP 变化时重建。返回 (cert_path, key_path)。"""
    from cryptography import x509
    from cryptography.x509.oid import NameOID
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa

    os.makedirs(CERT_DIR, exist_ok=True)

    need_regen = False
    if os.path.exists(CERT_FILE) and os.path.exists(KEY_FILE):
        try:
            old_cert = x509.load_pem_x509_certificate(
                open(CERT_FILE, 'rb').read()
            )
            san = old_cert.extensions.get_extension_for_class(
                x509.SubjectAlternativeName
            )
            old_ips = san.value.get_values_for_type(x509.IPAddress)
            if not any(str(ip) == ip_address for ip in old_ips):
                need_regen = True
        except Exception:
            need_regen = True
    else:
        need_regen = True

    if not need_regen:
        return CERT_FILE, KEY_FILE

    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    subject = issuer = x509.Name([
        x509.NameAttribute(NameOID.COMMON_NAME, ip_address),
        x509.NameAttribute(NameOID.ORGANIZATION_NAME, "MoVo PC"),
    ])
    cert = (
        x509.CertificateBuilder()
        .subject_name(subject)
        .issuer_name(issuer)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(datetime.datetime.utcnow())
        .not_valid_after(datetime.datetime.utcnow() + datetime.timedelta(days=3650))
        .add_extension(x509.SubjectAlternativeName([
            x509.DNSName("localhost"),
            x509.IPAddress(ipaddress.IPv4Address(ip_address)),
            x509.IPAddress(ipaddress.IPv4Address("127.0.0.1")),
        ]), critical=False)
        .sign(key, hashes.SHA256())
    )
    with open(CERT_FILE, "wb") as f:
        f.write(cert.public_bytes(serialization.Encoding.PEM))
    with open(KEY_FILE, "wb") as f:
        f.write(key.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.TraditionalOpenSSL,
            serialization.NoEncryption(),
        ))
    return CERT_FILE, KEY_FILE
