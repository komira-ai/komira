"""`notify_signal`: how the notification service tells open browsers that a
person's inbox changed, through the environment's relay. One stale signal per
person on every publish and state change; the signal carries no notification,
only `ref` `inbox`, and the browser refetches from the service's API.

  share.mojo         `inbox_share` (`<app>/inbox/<segment>`), `inbox_segment`
                     (a person's sub as a share segment, hashed when it is not
                     one) and `inbox_signal`, the signal itself.
  port.mojo          `InboxSignal`, the port; `SignalReport`, what a call came
                     to; `distinct_people`; `RecordingInboxSignal`, the
                     stand-in for a service's own tests.
  relay_signal.mojo  `RelayInboxSignal[C, T, K]`, the port over `relay_sdk`'s
                     `RelayClient`, never raising and naming each call
                     that failed anyone in one log line; `signal_failure_line`.

No pointer type appears in the public surface.
"""

from .share import (
    HASHED_SEGMENT_HEX_DIGITS,
    INBOX_REF,
    inbox_segment,
    inbox_share,
    inbox_signal,
)
from .port import (
    InboxSignal,
    RecordingInboxSignal,
    SignalReport,
    distinct_people,
)
from .relay_signal import (
    RelayInboxSignal,
    signal_failure_line,
)
