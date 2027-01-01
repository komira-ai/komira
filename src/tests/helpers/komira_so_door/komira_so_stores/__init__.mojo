# komira_so_stores: komira_test_fake_s3's and komira_test_fake_azure's
# in-memory fakes served on a loopback port, so a test reaches them through
# libkomira's own kernel connector. `LoopbackStore[C]` (loopback.mojo) serves
# one fake from a thread of its own until `stop` gives it back.
#
#     var s3 = LoopbackStore(seeded_fake_s3_connector^)
#     # ... a source naming s3.endpoint(), read through libkomira ...
#     var fake = s3^.stop()
from .loopback import LoopbackStore
