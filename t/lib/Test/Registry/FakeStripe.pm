# ABOUTME: Test helper: a small Stripe on a port of this machine, in a process of its own, for tests with several processes.
# ABOUTME: It keeps idempotency keys as Stripe does: the first answer again, and 409 while the first request still runs.
use 5.42.0;
use warnings;

package Test::Registry::FakeStripe;

use Mojo::IOLoop;
use Mojo::JSON qw( encode_json );
use Mojo::Server::Daemon;
use Mojo::UserAgent;
use Registry::Service::Stripe;
use Test::Registry::Fork qw( forget_inherited_handles reap );

# A stand-in for the wire under Registry::Service::Stripe, whose own code all runs. The service has no address of
# Stripe that a test can set, and makes its user agents itself, so requests are turned round where they are sent:
# those to api.stripe.com alone, and every other one goes where it was going.
# new(seconds => how long it takes to answer). Every request this process and the ones it forks
# then make to api.stripe.com goes there instead, until the object is gone.
sub new ( $class, %opt ) {
    pipe( my $reads, my $writes ) or die "pipe: $!";
    my $pid = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        Mojo::IOLoop->reset;
        my $daemon = Mojo::Server::Daemon->new( listen => ['http://127.0.0.1'], silent => 1 );
        _answer( $daemon, $opt{seconds} // 0.3 );
        $daemon->start;
        syswrite $writes, $daemon->ports->[0] . "\n";
        Mojo::IOLoop->start;
        POSIX::_exit(0);
    }
    close $writes;
    chomp( my $port = readline($reads) // die "the fake Stripe did not start\n" );
    my $self = bless { pid => $pid, port => $port, owner => $$, start_p => \&Mojo::UserAgent::start_p }, $class;
    no warnings 'redefine';
    my $start_p = $self->{start_p};
    *Mojo::UserAgent::start_p = sub ( $ua, $tx ) {
        my $url = $tx->req->url;
        $url->scheme('http')->host('127.0.0.1')->port($port) if ( $url->host // '' ) eq 'api.stripe.com';
        return $ua->$start_p($tx);
    };
    return $self;
}

sub _answer ( $daemon, $seconds ) {
    my ( %kept, @made, $in_use, %intent, %how );
    $in_use = 0;
    $daemon->unsubscribe('request')->on( request => sub ( $d, $tx ) {
        my $path = $tx->req->url->path->to_string =~ s{\A/v1/}{}r;
        my $give = sub ( $code, $body ) {
            $tx->res->code($code);
            $tx->res->headers->content_type('application/json');
            $tx->res->headers->header( 'Request-Id' => 'req_fake' );
            $tx->res->body( encode_json($body) );
            $tx->resume;
        };
        return $give->( 200, { made => \@made, in_use => $in_use } ) if $path eq '/seen';
        if ( $path eq '/set' ) {
            my $set = $tx->req->query_params->to_hash;
            exists $set->{$_} and $how{$_} = $set->{$_} for qw( down broken slow slow_for );
            if ( my $was = $intent{ $set->{intent} // '' } ) {
                $was->{$_} = $set->{$_} for grep { exists $set->{$_} } qw( status amount );
                $was->{last_payment_error} = { message => $set->{decline} } if $set->{decline};
            }
            return $give->( 200, {} );
        }

        my $sent = $tx->req->body;
        my $what = $tx->req->method . " $path";
        my $is   = sub ($way) { length( $how{$way} // '' ) && $what =~ /$how{$way}/ };
        return $give->( 503, { error => { type => 'api_error', message => 'We are down, payer@test.example.' } } )
            if $is->('down');
        if ( $tx->req->method eq 'GET' && $path =~ m{\Apayment_intents/(\w+)\z} && $intent{$1} ) {
            my $of      = $intent{$1};
            my $given   = 0;
            $given     += $_->{amount} for grep { $_->{path} eq 'refunds' && $_->{payment_intent} eq $of->{id} } @made;
            return $give->( 200, { payment_method => 'pm_fake', customer => 'cus_fake', %$of, latest_charge => { id => "ch_$of->{id}", object => 'charge', amount => 0 + ( $of->{amount} // 0 ), amount_refunded => $given } } );
        }
        if ( $what eq 'GET subscription_schedules' ) { return $give->( 200, { data => [] } ) }
        if ( $what eq 'GET refunds' ) { return $give->( 200, { data => [ grep { $_->{path} eq 'refunds' } @made ] } ) }

        my $key = $tx->req->headers->header('Idempotency-Key');
        if ( defined $key && ( my $first = $kept{$key} ) ) {
            return $give->( 400, { error => { type => 'idempotency_error', message => 'Other parameters under one key, payer@test.example' } } )
                if $first->{sent} ne $sent;
            return $give->( $first->{code}, $first->{body} ) if $first->{body};
            $in_use++;
            return $give->( 409, { error => { type => 'invalid_request_error', code => 'idempotency_key_in_use',
                message => 'There is currently another request in progress using this idempotency key.' } } );
        }
        my $slot = { sent => $sent, code => 200 };
        $kept{$key} = $slot if defined $key;
        if ( $is->('broken') ) {
            $slot->@{qw( code body )} = ( 500, { error => { type => 'api_error', message => 'Something broke, payer@test.example' } } );
            return $give->( $slot->@{qw( code body )} );
        }
        Mojo::IOLoop->timer( ( $is->('slow') ? $how{slow_for} : $seconds ) => sub {
            my $n       = @made + 1;
            my $asked   = $tx->req->body_params->to_hash;
            my ($ended) = $path =~ m{\Apayment_intents/(\w+)/cancel\z};
            if ( $ended && ( $intent{$ended} // {} )->{status} && $intent{$ended}{status} =~ /\A(?:succeeded|processing|canceled)\z/ ) {
                $slot->@{qw( code body )} = ( 400, { error => { type => 'invalid_request_error', code => 'payment_intent_unexpected_state',
                    message => "You cannot cancel this PaymentIntent because it has a status of $intent{$ended}{status}." } } );
                return $give->( $slot->@{qw( code body )} );
            }
            $intent{$ended}{status} = 'canceled' if $ended;
            my $body = $path eq 'payment_intents'
                    ? { id => "pi_fake_$n", client_secret => "pi_fake_${n}_secret", status => 'requires_payment_method', amount => $asked->{amount},
                        metadata => { map { /\Ametadata\[(.+)\]\z/ ? ( $1 => $asked->{$_} ) : () } keys %$asked } }
                : $path eq 'customers'     ? { id => "cus_fake_$n" }
                : $ended                   ? { id => $ended, status => 'canceled' }
                : $path eq 'refunds'       ? { id => "re_fake_$n", status => 'succeeded', $asked->%{qw( amount payment_intent )} }
                : $path eq 'accounts'      ? { id => "acct_fake_$n" }
                : $path eq 'account_links' ? { id => "link_$n", url => 'https://connect.stripe.com/setup/fake' }
                :                            { id => "obj_fake_$n" };
            $intent{ $body->{id} } = {%$body} if $path eq 'payment_intents';
            push @made, { path => $path, id => $body->{id}, %$asked };
            $slot->{body} = $body;
            $give->( 200, $body );
        } );
    } );
    return;
}

# set(intent => its id, status =>, amount =>, decline => what the card's bank said): what became of an intent.
# set(down => pattern): it fails each request whose "METHOD path" matches, and with '' none. broken => pattern does so with
# an answer that it keeps for the key, and slow => pattern, slow_for => seconds, takes that long.
sub set ( $self, %state ) {
    Mojo::UserAgent->new->get( "http://127.0.0.1:$self->{port}/set" => form => \%state )->result;
    return $self;
}

# What it made, in order, each { path, id, and the parameters sent }; and how often a key was in use.
sub seen ($self) { Mojo::UserAgent->new->get("http://127.0.0.1:$self->{port}/seen")->result->json }

sub DESTROY ($self) {
    return if $$ != $self->{owner};
    local ( $?, $! );
    no warnings 'redefine';
    *Mojo::UserAgent::start_p = $self->{start_p};
    kill TERM => $self->{pid};
    reap( $self->{pid}, 5 );
    return;
}

1;
