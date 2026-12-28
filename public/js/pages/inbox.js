// ABOUTME: A family's message inbox: filtering by type and unread, and marking a message read
// ABOUTME: from its button or its link.
(function () {
    'use strict';

    if (!document.getElementById('apply-filters')) return;

    // Filter functionality
    document.getElementById('apply-filters').addEventListener('click', function() {
        const type = document.getElementById('type-filter').value;
        const unread = document.getElementById('unread-filter').value;

        let url = new URL(window.location);
        url.searchParams.delete('page'); // Reset to first page

        if (type) {
            url.searchParams.set('type', type);
        } else {
            url.searchParams.delete('type');
        }

        if (unread) {
            url.searchParams.set('unread', unread);
        } else {
            url.searchParams.delete('unread');
        }

        window.location.href = url.toString();
    });

    // Tells the server the reader has read a message, with the page's own CSRF token.
    function markRead(messageId) {
        return fetch(`/messages/${messageId}/mark_read`, {
            method: 'POST',
            headers: { 'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]').getAttribute('content') }
        });
    }

    // Mark as read functionality
    document.querySelectorAll('.mark-read-btn').forEach(button => {
        button.addEventListener('click', async function(e) {
            e.preventDefault();
            const messageId = this.dataset.messageId;

            try {
                const response = await markRead(messageId);

                if (response.ok) {
                    // Remove the unread indicator and button. The card is found first: a
                    // removed button has none.
                    const messageCard = this.closest('.message-card');
                    messageCard.classList.remove('is-unread');
                    messageCard.querySelector('.item-dot').remove();
                    this.remove();

                    // Update unread count
                    const unreadBadge = document.querySelector('.unread-count');
                    if (unreadBadge) {
                        const currentCount = parseInt(unreadBadge.textContent, 10);
                        if (currentCount > 1) {
                            unreadBadge.textContent = `${currentCount - 1} unread`;
                        } else {
                            unreadBadge.remove();
                        }
                    }
                }
            } catch (error) {
                console.error('Failed to mark message as read:', error);
            }
        });
    });

    // Auto-mark as read when clicking message link
    document.querySelectorAll('.message-link').forEach(link => {
        link.addEventListener('click', async function(e) {
            const messageId = this.dataset.messageId;
            const isUnread = this.closest('.is-unread');

            if (isUnread) {
                try {
                    await markRead(messageId);
                } catch (error) {
                    console.error('Failed to mark message as read:', error);
                }
            }
        });
    });
})();
