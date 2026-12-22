requires 'perl' => 'v5.42.0';
requires "Mojolicious::Plugin::HTMX";
requires 'App::Sqitch';
requires 'Clone';
requires 'Crypt::Passphrase';
requires 'DateTime';
requires 'DateTime::Format::Pg';
requires 'Function::Parameters';
requires 'Lexical::SealRequireHints';
requires 'Params::Util';
requires 'Crypt::Passphrase::Argon2';
requires 'Crypt::Passphrase::Bcrypt';
requires 'CBOR::XS';           # WebAuthn attestation object and COSE key decoding
requires 'CryptX';             # Crypt::PK::ECC (ES256), Crypt::PK::RSA (RS256), Crypt::PK::Ed25519 (EdDSA)
requires 'Crypt::URandom';     # Cryptographic random bytes for challenges and tokens
requires 'DBD::Pg';
# Minion::Backend::Pg 13 loads Mojo::Pg 5 without declaring it.
requires 'Mojo::Pg', '>= 5.0';
requires 'Mojolicious', '>= 9.41';
requires 'MCP', '== 0.15';
requires 'Module::Runtime';    # loads workflow step classes without a string eval
requires 'Object::Pad';
requires 'Sub::Identify';
requires 'YAML::XS';
requires 'XML::LibXML';      # parses uploaded SVG logos with network and entity expansion off
requires 'Test::PostgreSQL';
requires 'Test::MockObject';
requires 'Capture::Tiny';    # tests capture stderr from failure paths they provoke
# Production's minion schema is at migration 26, which Minion 13.0 added; an older
# Minion refuses to start against it.
requires 'Minion', '>= 13.0';
requires 'Minion::Backend::Pg';
requires 'Email::Simple';
requires 'Email::Sender::Simple';
# Email::Sender's SMTP transport needs it to sign in to the mail relay, and loads it only then.
requires 'Authen::SASL';
requires 'JSON';
# Mojo::JSON encodes through Cpanel::JSON::XS whenever one is installed, and setup-perl's
# Perl ships 4.37, which writes a core boolean (`true` under `use 5.42.0`) as 1. 4.38 writes true.
requires 'Cpanel::JSON::XS', '4.38';
requires 'Text::Unidecode';
requires 'Text::CSV_XS';
requires 'IO::Socket::SSL';
# IO::Socket::SSL's Makefile.PL adds Mozilla::CA as a prerequisite at build
# time when OpenSSL's OPENSSLDIR has no CA store, as on CI's setup-perl
# toolchain. `carton install --deployment` refuses anything the snapshot does
# not name, so it is pinned here rather than left to that decision.
requires 'Mozilla::CA';
requires 'SlapbirdAPM::Agent::Mojo';
requires 'CBOR::XS';
requires 'CryptX';
requires 'Crypt::URandom';
