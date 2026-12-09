#!/usr/bin/env perl
# ABOUTME: The production image must install the versions cpanfile.snapshot pins, not whatever CPAN serves.
# ABOUTME: Docker is not available to the suite, so this reads the Dockerfile statically (01a2047d).

use 5.42.0;
use warnings;
use Test::More;

# `cpanm --installdeps` ignores cpanfile.snapshot, so a build picked up whatever
# CPAN served that day and a CPAN-side change reached production untested.
# CI installs with `carton install --deployment`; the image must do the same.
open my $fh, '<', 'Dockerfile' or die "read Dockerfile: $!";
my @lines = grep { !/^\s*#/ } <$fh>;
my $docker = join '', @lines;
$docker =~ s/\\\n/ /g;    # join continued RUN lines

like $docker, qr/carton install --deployment/, 'installs with carton install --deployment';
unlike $docker, qr/cpanm[^&\n]*--installdeps/, 'does not resolve dependencies from CPAN with cpanm --installdeps';
like $docker, qr/COPY\s+cpanfile\s+cpanfile\.snapshot/, 'copies the snapshot beside the cpanfile';
like $docker, qr{COPY --from=builder /app/local /app/local}, 'carries the installed ./local into the runtime image';
like $docker, qr{ENV PERL5LIB=/app/local/lib/perl5:/app/lib}, 'and puts it on PERL5LIB';
like $docker, qr{ENV PATH=/app/local/bin:}, 'and its bin (sqitch) on PATH';

done_testing;
