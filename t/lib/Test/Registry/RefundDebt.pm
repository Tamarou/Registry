# ABOUTME: Test-only writer of the refund-increment debt the platform runbook reads.
# ABOUTME: Production no longer records one; its readers and settlers still read what this leaves.
use 5.42.0;

package Test::Registry::RefundDebt;

use Exporter 'import';
use Mojo::JSON qw( encode_json );

our @EXPORT_OK = qw( owe_increment );

# Appends one unsettled increment of $cents to the payment's debt, clamped to
# what the charge has left, and marks the row refund_pending. Returns the
# increment's seq, or nothing when the charge has no headroom left.
sub owe_increment ( $db, $payment, $cents, $children = [] ) {
    $db = $db->db if $db isa Registry::DAO;
    my $row = $db->query( <<'SQL', $cents, $cents, encode_json($children), $payment->id )->hash;
        UPDATE payments
           SET refund_seq        = refund_seq + 1,
               refund_owed_cents = refund_owed_cents + LEAST(
                   ?::integer, amount_cents - refund_owed_cents - refunded_cents),
               refund_increments = refund_increments || jsonb_build_object(
                   'seq',        refund_seq + 1,
                   'cents',      LEAST(
                       ?::integer, amount_cents - refund_owed_cents - refunded_cents),
                   'children',   ?::jsonb,
                   'settled_at', NULL ),
               status = 'refund_pending'
         WHERE id = ?
           AND amount_cents > refund_owed_cents + refunded_cents
     RETURNING refund_seq
SQL
    return $row && $row->{refund_seq};
}

1;
