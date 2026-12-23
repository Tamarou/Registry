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

    // Mark as read functionality
    document.querySelectorAll('.mark-read-btn').forEach(button => {
        button.addEventListener('click', async function(e) {
            e.preventDefault();
            const messageId = this.dataset.messageId;

            try {
                const response = await fetch(`/messages/${messageId}/mark_read`, {
                    method: 'POST',
                    headers: {
                        'Content-Type': 'application/json',
                    }
                });

                if (response.ok) {
                    // Remove the unread indicator and button
                    this.remove();
                    const messageCard = this.closest('.is-unread');
                    if (messageCard) {
                        messageCard.classList.remove('is-unread');
                    }

                    // Update unread count
                    const unreadBadge = document.querySelector('.unread-count');
                    if (unreadBadge) {
                        const currentCount = parseInt(unreadBadge.textContent.split(' ')[0]);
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
                    await fetch(`/messages/${messageId}/mark_read`, {
                        method: 'POST',
                        headers: {
                            'Content-Type': 'application/json',
                        }
                    });
                } catch (error) {
                    console.error('Failed to mark message as read:', error);
                }
            }
        });
    });
})();
