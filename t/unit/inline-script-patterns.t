#!/usr/bin/env perl
# ABOUTME: Test::Registry::InlineScript finds each thing in a template's text the browser policy stops, at the line it starts.
# ABOUTME: Each pattern in both quote styles, in capitals and split over lines, and what looks like one and is not.
use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::InlineScript;

# What find() returns, as "line what" strings.
sub found ($text) { [ map {"$_->{line} $_->{what}"} Test::Registry::InlineScript::find($text) ] }

# Each sample is put after two lines of text, so what starts it is on line 3.
my %finds = (
    'inline script' => [
        q{<script>alert(1)</script>},
        q{<SCRIPT>alert(1)</SCRIPT>},
        q{<script type="text/javascript">alert(1)</script>},
        q{<script type='module'>alert(1)</script>},
        qq{<script\n  type="text/javascript"\n>alert(1)</script>},
        q{<script data-src="/a.js">alert(1)</script>},
        q{<script data-note="a > b, src=x">alert(1)</script>},
        q{<script nonce="<%= $nonce %>">alert(1)</script>},
    ],
    'event attribute' => [
        q{<button onclick="go()">Go</button>},
        q{<button onclick='go()'>Go</button>},
        q{<button ONCLICK="go()">Go</button>},
        qq{<button onclick\n  =\n  "go()">Go</button>},
        q{<script src="/a.js" onload="go()"></script>},
        q{<img/onerror="go()" src="x">},
        q{<button class="x"onclick="go()">Go</button>},
        q{<button class='x'onclick='go()'>Go</button>},
        q{%= link_to Go => '/a', onclick => 'go()'},
        q{%= link_to Go => '/a', 'onclick' => 'go()'},
        q{%= link_to Go => '/a', "onclick" => 'go()'},
    ],
    'javascript: address' => [
        q{<a href="javascript:go()">Go</a>},
        q{<a href='javascript:go()'>Go</a>},
        q{<a href="JavaScript:go()">Go</a>},
        q{<a href=javascript:go()>Go</a>},
    ],
    'hx-on' => [
        q{<p hx-on="click: go()"></p>},
        q{<p hx-on:click='go()'></p>},
        q{<p hx-on::after-request="go()"></p>},
        q{<p hx-on-click="go()"></p>},
        q{<p data-hx-on:click="go()"></p>},
        q{<p HX-ON:CLICK="go()"></p>},
        qq{<p hx-on:click\n  =\n  "go()"></p>},
    ],
    'script in an HTMX attribute' => [
        q{<p hx-vals="js:{a: go()}"></p>},
        q{<p hx-vals='js:{a: go()}'></p>},
        q{<p hx-vals='javascript:{a: go()}'></p>},
        q{<p hx-headers="js:{a: go()}"></p>},
        q{<p hx-headers='javascript:{a: go()}'></p>},
        q{<p HX-VALS="JS:{a: go()}"></p>},
        qq{<p hx-vals\n  =\n  "\n  js:{a: go()}"></p>},
        q{<p hx-request='js:{timeout: go()}'></p>},
        q{<p hx-request="javascript:{timeout: go()}"></p>},
        q{<p hx-vars="a:go()"></p>},
        q{<p data-hx-vars='a:go()'></p>},
        q{%= link_to Go => '/a', 'hx-vars' => 'a:go()'},
    ],
    'hx-trigger filter' => [
        q{<p hx-trigger="click[ctrlKey]"></p>},
        q{<p hx-trigger='keyup[key=="Enter"]'></p>},
        q{<p hx-trigger=click[ctrlKey]></p>},
        q{<p hx-trigger="load, every 1s [go()]"></p>},
        q{<p hx-trigger='change from:input[name="a"], click[go()]'></p>},
        q{<p HX-TRIGGER="click[ctrlKey]"></p>},
        qq{<p hx-trigger\n  =\n  "load,\n  click[ctrlKey]"></p>},
    ],
);

for my $what ( sort keys %finds ) {
    subtest "$what is found, once, where it starts" => sub {
        is_deeply found("<h1>Page</h1>\n\n$_"), ["3 $what"], $_ =~ s/\n/\\n/gr for $finds{$what}->@*;
    };
}

subtest 'an attribute on a later line of its tag is found at its own line' => sub {
    is_deeply found(qq{<button class="btn"\n        type="button"\n        onclick="go()">Go</button>}), ['3 event attribute'];
};

subtest 'every one is returned, in the order they stand' => sub {
    is_deeply found(<<~'HTML'), [ '1 hx-on', '2 event attribute', '2 javascript: address', '3 inline script', '6 inline script' ];
        <p hx-on:click="go()"></p>
        <a onclick="go()" href="javascript:go()">Go</a>
        <script>
          go();
        </script>
        <script>go()</script>
        HTML
};

subtest 'what only looks like one is not found' => sub {
    is_deeply found($_), [], $_ =~ s/\n/\\n/gr for (
        q{<script src="/js/a.js"></script>},
        q{<script src='/js/a.js' defer></script>},
        q{<SCRIPT SRC="/js/a.js"></SCRIPT>},
        qq{<script\n  src="/js/a.js"\n></script>},
        q{<script src="<%= static_url %>/js/a.js"></script>},
        q{<script src="<%= url_for("a") %>"></script>},
        q{<script data-note="a > b" src="/js/a.js"></script>},
        q{<script type="application/ld+json">{"a":1}</script>},
        q{<script type='application/ld+json'>{"a":1}</script>},
        q{<script TYPE="Application/LD+JSON">{"a":1}</script>},
        q{<p hx-trigger="change delay:300ms"></p>},
        q{<p hx-trigger="change from:input[name=a]"></p>},
        q{<p hx-trigger="load"></p><p data-list="[1]"></p>},
        q{<p hx-vals='{"a":1}'></p>},
        q{<p hx-headers='{"X-As-Tenant":"a"}'></p>},
        q{<p hx-request='{"timeout":100}'></p>},
        q{<p>This page needs javascript to work, and hx-only is no attribute.</p>},
        q{<p data-on="1">Based on that, once done.</p>},
        '',
    );
    is_deeply found(undef), [], 'no text at all';
};

done_testing;
