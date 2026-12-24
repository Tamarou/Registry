use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Command::template :isa(Mojolicious::Command) {

    field $description :reader = 'Template management commands';
    field $usage :reader       = <<~"END";
        usage: $0 template <command> <tenant> [<args>]

          list available tenants: $0 tenant list

          commands:
            * list - list available templates
            * show <id> - show details about a template
            * import [<name>...] - import templates from the filesystem: every
              file under templates/, or only the named ones (such as
              admin-dashboard/dashboard-overview). Importing every file
              overwrites each of the tenant's unstamped copies that differs
              from its file; naming templates touches only those copies.

        END

    method run( $cmd, $schema, @args ) {
        my $dao = $self->app->dao;

        if ( $cmd eq 'list' ) {
            my @templates = $dao->find( 'Registry::DAO::Template', {} );
            say sprintf '%s (%s)', $_->name, $_->id
              for sort { $a->name cmp $b->name } @templates;

            return;
        }

        if ( $cmd eq 'show' ) {
            my ($id) = @args;
            my $template =
              $dao->find( 'Registry::DAO::Template', { id => $id } );

            say <<~"END";

            # Tepmlate ${ \$template->name } (${ \$template->id })

            Created: ${ \$template->created_at }

            Notes:
                ${ \$template->notes }

            Content:
            ```
            ${ \$template->content	}
            ```
            END

            return;
        }

        # Handle command aliases
        $cmd = 'load' if $cmd eq 'import';

        if ( my $method = $self->can($cmd) ) {
            return $self->$method($schema // 'registry', @args);
        }

        die <<~"END";
        Unknown command `template $cmd` ... did you mean `$0 template $schema $cmd @args`?

        $usage
        END
    }

    method load ($schema = 'registry', @names) {
        my $dao = $self->app->dao($schema);
        my $dir = $self->app->home->child('templates');
        my @shipped = $dir->list_tree->grep(qr/\.html\.ep$/)->each;
        my @files   = @names ? () : @shipped;

        # Every name is checked before any row is written.
        for my $name (@names) {
            die "not a template name: $name\n" unless $name =~ m{\A[\w-]+(?:/[\w-]+)*\z};
            my $file = $dir->child("$name.html.ep");
            die "no template file for $name\n" unless -f $file;
            push @files, $file;
        }

        for my $file (@files) {
            Registry::DAO::Template->import_from_file( $dao, $file );
            say sprintf "Imported template '%s'",
              $file->to_rel('templates');
        }
        # Registry's templates are what tenants copied: carry the change into their unedited copies.
        if ( $schema eq 'registry' ) {
            my $moved = Registry::DAO::Template->refresh_tenant_copies( $dao->db );
            say "Refreshed $moved tenant template copies";

            # Name each row this import did not bring up to date. Every file counts
            # as shipped, whichever templates the import was asked for.
            my %shipped = map { $_->to_rel($dir) =~ s/\.html\.ep$//r => 1 } @shipped;
            for my $row ( Registry::DAO::Template->edited_rows( $dao->db, \%shipped ) ) {
                say "edited template: $row->{schema} $row->{name}",
                  $row->{inline_script} ? ' (has an inline script)' : '',
                  $row->{no_file}       ? ' (no template file)'     : '';
            }
        }
        return;
    }
}

