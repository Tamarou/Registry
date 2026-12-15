# ABOUTME: Serves a tenant's logo at /brand/logo/<sha>.<ext>: only the request tenant's current sha,
# ABOUTME: immutable and under its own sandbox CSP, without ever touching the session so an edge cache can hold it.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Controller::Brand :isa(Registry::Controller) {
    use Registry::DAO::Tenant;
    use Registry::DAO::TenantBrand;

    # Stricter than the shared policy: an SVG opened directly runs no script, loads nothing and is sandboxed.
    use constant LOGO_CSP => q{default-src 'none'; style-src 'unsafe-inline'; sandbox};

    # GET (and HEAD) /brand/logo/*file. The name is the content's sha, so a URL never changes what it
    # names and may be cached for a year; any other name, type or method is a 404 nobody caches.
    method logo {
        return $self->_not_found unless $self->req->method =~ /\A(?:GET|HEAD)\z/;
        my ( $sha, $ext ) = ( $self->stash('file') // '' ) =~ /\A([0-9a-f]{64})\.([a-z]+)\z/
            or return $self->_not_found;

        my $registry = $self->dao('registry');
        my $tenant   = Registry::DAO::Tenant->find( $registry->db, { slug => $self->tenant } )
            or return $self->_not_found;
        my $logo = $tenant->logo_bytes( $registry->db, $sha );
        return $self->_not_found
            unless $logo && Registry::DAO::TenantBrand->extension_for( $logo->{type} ) eq $ext;

        my $headers = $self->res->headers;
        $headers->content_type( $logo->{type} );
        $headers->cache_control('public, max-age=31536000, immutable');
        $headers->header( 'Content-Security-Policy' => LOGO_CSP );
        $self->res->body( $logo->{bytes} );
        return $self->rendered(200);
    }

    # Plain text, not a page: a page would render the layout, which reads the session.
    method _not_found {
        $self->res->headers->content_type('text/plain;charset=UTF-8');
        $self->res->body('Not found');
        return $self->rendered(404);
    }
}

1;
