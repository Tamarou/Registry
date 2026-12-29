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
    my ( %kept, @made, $in_use );
    $in_use = 0;
    $daemon->unsubscribe('request')->on( request => sub ( $d, $tx ) {
        my $path = $tx->req->url->path->to_string =~ s{\A/v1/}{}r;
        my $give = sub ( $code, $body ) {
            $tx->res->code($code);
            $tx->res->headers->content_type('application/json');
            $tx->res->body( encode_json($body) );
            $tx->resume;
        };
        return $give->( 200, { made => \@made, in_use => $in_use } ) if $path eq '/seen';

        my $key  = $tx->req->headers->header('Idempotency-Key');
        my $sent = $tx->req->body;
        if ( defined $key && ( my $first = $kept{$key} ) ) {
            return $give->( 400, { error => { type => 'idempotency_error', message => 'Other parameters under one key' } } )
                if $first->{sent} ne $sent;
            return $give->( 200, $first->{body} ) if $first->{body};
            $in_use++;
            return $give->( 409, { error => { type => 'invalid_request_error', code => 'idempotency_key_in_use',
                message => 'There is currently another request in progress using this idempotency key.' } } );
        }
        my $slot = { sent => $sent };
        $kept{$key} = $slot if defined $key;
        Mojo::IOLoop->timer( $seconds => sub {
            my $n    = @made + 1;
            my $body = $path eq 'payment_intents' ? { id => "pi_fake_$n", client_secret => "pi_fake_${n}_secret", status => 'requires_payment_method' }
                : $path eq 'customers'                           ? { id => "cus_fake_$n" }
                : $path =~ m{\Apayment_intents/(\w+)/cancel\z} ? { id => $1, status => 'canceled' }
                : $path eq 'accounts'                            ? { id => "acct_fake_$n" }
                : $path eq 'account_links'                       ? { id => "link_$n", url => 'https://connect.stripe.com/setup/fake' }
                :                                                  { id => "obj_fake_$n" };
            push @made, { path => $path, id => $body->{id}, %{ $tx->req->body_params->to_hash } };
            $slot->{body} = $body;
            $give->( 200, $body );
        } );
    } );
    return;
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
