#!/usr/bin/env python3
"""Create/reuse a local signing identity. Never writes private keys into the repo."""
import os
import pathlib
import re
import secrets
import shutil
import subprocess
import tempfile

NAME = 'TabNest Local Development'
SIGNING_DIR = pathlib.Path.home() / 'Library/Application Support/TabNest/Signing'
CONFIG = SIGNING_DIR / 'identity.sha1'
KEYCHAIN = pathlib.Path.home() / 'Library/Keychains/login.keychain-db'


def run(*args, **kwargs):
    return subprocess.run(args, check=True, text=True, capture_output=True, **kwargs).stdout


def identities():
    output = run('/usr/bin/security', 'find-identity', '-v', '-p', 'codesigning', str(KEYCHAIN))
    return re.findall(r'^\s*\d+\)\s+([0-9A-F]{40}) "' + re.escape(NAME) + r'"$', output, re.M)


def save_identity(fingerprint):
    SIGNING_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
    temporary = SIGNING_DIR / 'identity.sha1.tmp'
    temporary.write_text(fingerprint + '\n')
    temporary.chmod(0o600)
    temporary.replace(CONFIG)
    print('Local signing identity:', NAME)
    print('Certificate SHA-1:', fingerprint)
    print('Configuration:', CONFIG)


def main():
    existing = identities()
    if CONFIG.exists():
        fingerprint = CONFIG.read_text().strip()
        if not re.fullmatch(r'[0-9A-F]{40}', fingerprint) or fingerprint not in existing:
            raise SystemExit('Configured identity is unavailable. Restore its certificate/private key; '
                             'the existing identity will not be silently replaced.')
        save_identity(fingerprint)
        return
    if len(existing) == 1:
        save_identity(existing[0])
        return
    if existing:
        raise SystemExit('Multiple local identities found; choose one explicitly instead of regenerating.')
    prior = subprocess.run(['/usr/bin/security', 'find-certificate', '-c', NAME, str(KEYCHAIN)],
                           capture_output=True)
    if prior.returncode == 0:
        raise SystemExit('A certificate already exists but is not a valid signing identity. '
                         'Check its trust/private key rather than generating a replacement.')
    openssl = shutil.which('openssl')
    if not openssl:
        raise SystemExit('openssl is required to create the local signing identity.')
    # TemporaryDirectory is private (0700); delete all PEM/PKCS#12 material after import.
    with tempfile.TemporaryDirectory(prefix='tabnest-signing-') as directory:
        temporary = pathlib.Path(directory)
        key = temporary / 'private.pem'
        certificate = temporary / 'certificate.pem'
        identity = temporary / 'identity.p12'
        extensions = temporary / 'certificate.cnf'
        extensions.write_text('''[req]
prompt = no
distinguished_name = subject
x509_extensions = signing
[subject]
CN = TabNest Local Development
[signing]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
''')
        run(openssl, 'req', '-new', '-x509', '-newkey', 'rsa:3072', '-sha256', '-nodes',
            '-days', '3650', '-config', str(extensions), '-keyout', str(key), '-out', str(certificate))
        fingerprint = run(openssl, 'x509', '-in', str(certificate), '-noout', '-fingerprint', '-sha1')
        fingerprint = fingerprint.strip().split('=', 1)[1].replace(':', '').upper()
        # The random wrapping password is transient and is never printed or persisted.
        environment = dict(os.environ, TABNEST_P12_PASSWORD=secrets.token_urlsafe(32))
        run(openssl, 'pkcs12', '-export', '-name', NAME, '-inkey', str(key), '-in', str(certificate),
            '-out', str(identity), '-keypbe', 'PBE-SHA1-3DES', '-certpbe', 'PBE-SHA1-3DES',
            '-macalg', 'sha1', '-passout', 'env:TABNEST_P12_PASSWORD', env=environment)
        run('/usr/bin/security', 'import', str(identity), '-k', str(KEYCHAIN), '-f', 'pkcs12',
            '-P', environment['TABNEST_P12_PASSWORD'], '-T', '/usr/bin/codesign')
        # Current-user trust for code signing only; no TLS/system-wide root trust.
        run('/usr/bin/security', 'add-trusted-cert', '-r', 'trustRoot', '-p', 'codeSign',
            '-k', str(KEYCHAIN), str(certificate))
        if fingerprint not in identities():
            raise SystemExit('Imported identity did not pass code-signing validation; configuration not changed.')
        save_identity(fingerprint)


if __name__ == '__main__':
    try:
        main()
    except subprocess.CalledProcessError as error:
        # Do not print command arguments (PKCS#12 wrapping passwords may be present).
        raise SystemExit('Signing setup failed: ' + (error.stderr or 'security/openssl operation failed').strip())
