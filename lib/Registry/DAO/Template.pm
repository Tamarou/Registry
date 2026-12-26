# ABOUTME: DAO class for DB-stored templates with content, metadata, and file import.
# ABOUTME: No page is made of them: the renderer reads files, and nothing may compile the text of a row.
use 5.42.0;
use Object::Pad;

class Registry::DAO::Template :isa(Registry::DAO::Object) {
    use Digest::SHA qw( sha256_hex );
    use Mojo::Util   qw( decode );
    use Registry::InlineScript;
    use Registry::Theme;

    field $id :param :reader;
    field $name :param :reader;
    field $slug :param :reader    = lc( $name =~ s/\s+/-/gr );
    field $content :param :reader = '';

    # Mojo::Pg's ->expand (in Object::find/create) decodes jsonb to a
    # hashref automatically.  ADJUST coerces NULL/undef to {} so callers
    # always get a hashref.
    field $metadata :param :reader = undef;
    field $notes :param :reader;
    field $created_at :param :reader;
    field $updated_at :param :reader = undef;

    ADJUST { $metadata //= {} }

    sub table { 'templates' }

    # Hash of a template's UTF-8 bytes. Both sides of every comparison are now
    # character strings, but Perl represents an all-ASCII one without the UTF8
    # flag, so encode conditionally rather than assuming.
    my sub _sha ($text) {
        my $bytes = $text // '';
        utf8::encode($bytes) if utf8::is_utf8($bytes);
        return sha256_hex($bytes);
    }

    sub import_from_file( $class, $dao, $file ) {
        # Parse the template name from the file path
        my $name = $file->to_rel('templates') =~ s/.html.ep//r;
        
        # Generate a sensible slug from the name for special slug handling
        my $slug;
        if ($name =~ m{^(.*)/index$}) {
            # For 'workflow/index' files, create a slug like 'workflow-index'
            # This handles the case where a template is referenced as 'workflow-index' in YAML
            $slug = lc( "$1-index" =~ s/\W+/-/gr );
        } else {
            # Normal slug generation
            $slug = lc( $name =~ s/\W+/-/gr );
        }
        
        # Check if template exists by name or slug (allowing for different ways to reference it)
        my $template = $dao->find( 'Registry::DAO::Template' => { name => $name } )
                    || $dao->find( 'Registry::DAO::Template' => { slug => $slug } );
        
        # Ensure UTF-8 encoding when reading file
        # slurp returns BYTES, and the comment it used to carry was wrong.
        # Handing bytes to DBD::Pg makes it read them as Latin-1 and encode each
        # one to UTF-8, so a checkmark stored as three bytes comes back as three
        # mojibake characters. That is why the deployed pricing template rendered
        # a mangled glyph for months after #346 fixed the file, and why the row
        # this import writes hashes to the double-encoded form of its own source.
        # Decode to characters and the database stores what the file says.
        my $bytes   = $file->slurp;
        my $content = decode( 'UTF-8', $bytes ) // $bytes;

        # Whether import may write is a question about this row, not about which
        # schema it is in. Registry is the root tenant rather than a different
        # kind of thing, so the same rule governs every schema: a row still
        # holding exactly what the last import left is unmodified and the file
        # may carry it forward; a row that has drifted from its stamp was
        # customised by whoever owns it, and import leaves it alone.
        #
        # The previous form returned early on any existing row, which protected
        # customisation by giving platform templates no deploy path at all --
        # the file changed, the deployed row did not, and nothing reconciled
        # them (#352).
        #
        # An unstamped row predates this mechanism. Treating it as unmodified is
        # what lets those rows reconcile the first time; from then on every row
        # carries a stamp and an edit is protected.
        if ($template) {
            my $metadata = $template->metadata // {};
            my $stamp    = $metadata->{imported_sha256};

            # Drifted from its stamp: customised by whoever owns the row.
            return $template
              if defined $stamp && $stamp ne _sha( $template->content );

            if ( $content eq $template->content ) {
                # Already says what the file says. Stamp it anyway if it
                # predates stamping, without moving updated_at -- otherwise it
                # stays unstamped for good, and a later customisation would be
                # read as bootstrap and overwritten. Only 29 of 131 production
                # rows were stamped by the first run for exactly this reason.
                $dao->db->update(
                    'templates',
                    { metadata =>
                        { -json => { %$metadata, imported_sha256 => _sha($content) } } },
                    { id => $template->id },
                ) unless defined $stamp;
                return $template;
            }

            $dao->db->update(
                'templates',
                {
                    content  => $content,
                    metadata =>
                      { -json => { %$metadata, imported_sha256 => _sha($content) } },
                    updated_at => \'now()',
                },
                { id => $template->id },
            );
            return $dao->find( 'Registry::DAO::Template' => { id => $template->id } );
        }

        $template = $dao->create(
            'Registry::DAO::Template' => {
                name     => $name,
                slug     => $slug,
                content  => $content,
                metadata => { -json => { imported_sha256 => _sha($content) } },
            }
        );
        
        # Try to link the template to a workflow step if it matches the pattern
        if ($template) {
            my ( $workflow_name, $step ) = $name =~ /^(?:(.*)\/)?(.*)$/;
            
            # Skip if no workflow name found
            return $template unless $workflow_name;
            
            # Handle index template special case (as landing)
            $step = 'landing' if $step eq 'index';
            
            # Try to find the workflow by slug
            my $workflow = $dao->find( 'Registry::DAO::Workflow' => { slug => $workflow_name });
            return $template unless $workflow;
            
            # Try to find the step in the workflow
            my $workflow_step = $workflow->get_step( $dao->db, { slug => $step });
            return $template unless $workflow_step;
            
            # Set the template on the step
            $workflow_step->set_template( $dao->db, $template );
        }
        
        return $template;
    }

    # The slug of each tenant whose schema has a templates table. A half-made
    # tenant has none, and boot must not stop for it.
    my sub _tenants_with_templates ($db) {
        require Registry::DAO::Tenant;
        return map { $_->{slug} } grep {
            $_->{present} && $db->query( 'SELECT to_regclass(?)', $db->dbh->quote_identifier( $_->{slug} ) . '.templates' )->array->[0]
        } Registry::DAO::Tenant->slugs_with_schema_presence($db);
    }

    # Carry registry's current templates into every tenant's copies. A copy is
    # made with registry's row, stamp included, so a copy whose content still
    # hashes to its stamp is unedited and follows registry; an edited one,
    # an unstamped one (nothing says it is unedited) and one registry no
    # longer has are left alone. Run after registry's own import, at boot and
    # by `registry template import registry`. Returns how many copies moved.
    sub refresh_tenant_copies ( $class, $db ) {
        my $sha = sub ($col) {"encode(sha256(convert_to($col, 'UTF8')), 'hex')"};
        my $moved = 0;
        for my $slug ( _tenants_with_templates($db) ) {
            my $schema = $db->dbh->quote_identifier($slug);
            $moved += $db->query( qq{
                UPDATE $schema.templates t
                   SET content    = r.content,
                       metadata   = coalesce(t.metadata, '{}') || jsonb_build_object('imported_sha256', ${\ $sha->('r.content') }),
                       updated_at = now()
                  FROM registry.templates r
                 WHERE r.name = t.name
                   AND r.content IS DISTINCT FROM t.content
                   AND t.metadata->>'imported_sha256' = ${\ $sha->('t.content') }
            } )->rows;
        }
        return $moved;
    }

    # The names that are Markdown pages now, as keys. Nothing shows a stored row of one, though each schema may
    # still have it from before.
    sub converted_names ($class) {
        return { map { $_ => 1 } Registry::Theme->version( Registry::Theme->newest )->page_names->@* };
    }

    # Every stored row, in registry and each tenant, that a deploy's import will
    # not bring up to date: its content is not what its stamp names, it has no
    # stamp, or no file of its name is shipped. A page that is Markdown now is
    # left out: there is nothing to do about its row. $shipped has a key for each
    # template file's name. Returns { schema, name, inline_script, no_file }
    # for each, by schema then name; inline_script is 1 when the row holds
    # something the browser policy stops. Run after refresh_tenant_copies.
    sub edited_rows ( $class, $db, $shipped ) {
        my $converted = $class->converted_names;
        my @edited;
        for my $slug ( sort 'registry', _tenants_with_templates($db) ) {
            my $schema = $db->dbh->quote_identifier($slug);
            my $rows   = $db->query( "SELECT name, content, metadata->>'imported_sha256' AS stamp FROM $schema.templates" )->hashes;
            for my $row ( sort { $a->{name} cmp $b->{name} } grep { !$converted->{ $_->{name} } } @$rows ) {
                my $no_file = $shipped->{ $row->{name} } ? 0 : 1;
                next if !$no_file && ( $row->{stamp} // '' ) eq _sha( $row->{content} );
                push @edited, {
                    schema        => $slug,
                    name          => $row->{name},
                    inline_script => Registry::InlineScript::find( $row->{content} ) ? 1 : 0,
                    no_file       => $no_file,
                };
            }
        }
        return @edited;
    }
}
