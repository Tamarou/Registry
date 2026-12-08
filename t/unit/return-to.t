#!/usr/bin/env perl
# ABOUTME: Unit tests for Registry::Utility::ReturnTo::safe, the open-redirect gate
# ABOUTME: for post-login return paths: same-host paths only, checked in raw and decoded form.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Registry::Utility::ReturnTo;

is Registry::Utility::ReturnTo::safe('/oauth/authorize?client_id=x&state=y'),
    '/oauth/authorize?client_id=x&state=y', 'a same-host path with a query is kept';
is Registry::Utility::ReturnTo::safe('/oauth/authorize?redirect_uri=https%3A%2F%2Fclaude.ai%2Fcb'),
    '/oauth/authorize?redirect_uri=https%3A%2F%2Fclaude.ai%2Fcb', 'an encoded URL in the query is data, not a target';

is Registry::Utility::ReturnTo::safe( '/' . ( 'a' x 2047 ) ), '/' . ( 'a' x 2047 ), 'the length limit is inclusive';

is Registry::Utility::ReturnTo::safe($_), undef, 'refuses ' . ( length( $_ // "" ) > 40 ? 'long value' : ( $_ // 'undef' ) =~ s/([^\x20-\x7e])/sprintf '\\x%02x', ord $1/ger )
    for
    'https://evil.com/', '//evil.com/', '/\\evil.com', '\\\\evil.com', 'javascript:alert(1)',
    "/x\r\nSet-Cookie: a", "/x\ty", "/x\ny", 'oauth/authorize', '/' . ( 'a' x 2048 ), '', undef,
    '/a://evil.com', '/%2F%2Fevil.com', '/%2fevil.com', '/%5Cevil.com', '/%5cevil.com',
    '/ok%0d%0aSet-Cookie:a', '/ok%09x', '/a/%5C..%5Cevil', '/ok%00', '//%2Fevil.com',
    "/a\x{FF0F}b", '/' . ( "\x{FF21}" x 2046 ), '/a%80', '/a b', "/a\x{80}";

done_testing;
