# ABOUTME: The tenant's brand: /admin/brand, where its admin sets display name, accent and logo, and
# ABOUTME: /brand/logo/<sha>.<ext>, the current logo, immutable, under its own CSP and without touching the session.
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

    # GET /admin/brand: the tenant admin's brand form, with the saved accent previewed.
    method edit {
        my $tenant = $self->_tenant or return;
        return $self->_form( $tenant, 200 );
    }

    # POST /admin/brand. Every field the form sends goes to one TenantBrand->set, so a refusal
    # of any of them stores none. A field the request leaves out is kept.
    method save {
        my $tenant = $self->_tenant or return;
        # Over the server's request limit the body was cut short, so none of it is trusted.
        return $self->_form( $tenant, 413,
            error => 'The upload is larger than the server accepts; a logo may be at most '
                . Registry::DAO::TenantBrand::MAX_LOGO_BYTES . ' bytes.' )
            if $self->req->is_limit_exceeded;

        my $data = {};
        for my $field (qw(display_name accent_color)) {
            next unless defined( my $value = $self->param($field) );
            $value =~ s/\A\s+|\s+\z//g;
            $data->{$field} = length $value ? $value : undef;
        }

        my $error;
        my $upload = $self->req->upload('logo');
        if ( $upload && length( $upload->filename // '' ) ) {
            $error = _logo_type_error($upload) or do {
                $data->{logo}      = $upload->slurp;
                $data->{logo_type} = Registry::DAO::TenantBrand->type_for_filename( $upload->filename );
            };
        }
        elsif ( $self->param('remove_logo') ) {
            $data->{logo} = undef;
        }

        if ( !$error && %$data ) {
            my $db = $self->dao('registry')->db;
            # Only a refusal of a value is the form's to show; anything else is a 500.
            eval { $tenant->set_brand( $db, $data, $self->stash('current_user')->{id} ); 1 } or do {
                my $err = $@;
                die $err unless $err isa Registry::DAO::TenantBrand::Refused;
                $error = $err->message =~ s/\s+\z//r;
            };
        }
        return $self->_form( $tenant, 400, error => $error, typed => $data ) if $error;

        $self->flash( success => 'Brand saved.' );
        return $self->redirect_to('admin_brand');
    }

    # Why an upload's declared type cannot be trusted, or undef. The file name chooses the type the
    # DAO then holds the bytes to; a multipart type that says otherwise is refused, not overridden.
    sub _logo_type_error ($upload) {
        my $type = Registry::DAO::TenantBrand->type_for_filename( $upload->filename )
            or return 'logo must be an .svg, .png or .webp file; SVG, PNG or WebP only';
        my ($declared) = lc( $upload->headers->content_type // '' ) =~ m{\A\s*([^;\s]+)};
        return undef if !defined $declared || $declared eq $type || $declared eq 'application/octet-stream';
        return "logo file " . $upload->filename . " was sent as $declared; it must be $type";
    }

    method _tenant {
        my $tenant = Registry::DAO::Tenant->find( $self->dao('registry')->db, { slug => $self->tenant } );
        return $tenant if $tenant;
        $self->render( text => 'Tenant not found', status => 404 );
        return undef;
    }

    # The form shows what was typed on a refusal, else what is saved; the preview shows only what is saved.
    method _form ( $tenant, $status, %opt ) {
        my $db    = $self->dao('registry')->db;
        my $saved = $tenant->brand($db);
        my $row   = Registry::DAO::TenantBrand->for_tenant( $db, $tenant->id );
        my $typed = $opt{typed} // {};
        return $self->render(
            template => 'admin/brand/index',
            status   => $status,
            error    => $opt{error},
            saved    => $saved,
            form     => {
                display_name => exists $typed->{display_name} ? $typed->{display_name} : $row && $row->display_name,
                accent_color => exists $typed->{accent_color} ? $typed->{accent_color} : $row && $row->accent_color,
            },
        );
    }

    # Plain text, not a page: a page would render the layout, which reads the session.
    method _not_found {
        $self->res->headers->content_type('text/plain;charset=UTF-8');
        $self->res->body('Not found');
        return $self->rendered(404);
    }
}

1;
