# =============================================================================
# email_code -- one-time email codes and the email verification marker, for a
#   login service.
# =============================================================================
#
#   store.mojo       EmailCodeStore[DB]: issue and redeem codes, mark and read
#                    the verification marker, over any db `Database`
#   purpose.mojo     EmailCodePurpose: verify, sign-in
#   hash.mojo        CodeHashKey and email_code_hash, the one keyed hash a
#                    store keeps of a code
#   schema.mojo      the tables and the code statuses
#   migrations.mojo  the SQL migration chain
#   errors.mojo      the refusal texts
# =============================================================================

from .errors import ERR_EMPTY_EMAIL, ERR_NO_FREE_CODE, ERR_SHORT_KEY
from .hash import CODE_HASH_KEY_MIN_BYTES, CodeHashKey, email_code_hash
from .migrations import EMAIL_CODE_MIGRATION_LEDGER, email_code_migrations, migrate
from .purpose import EmailCodePurpose
from .schema import (
    CODE_PENDING,
    CODE_USED,
    CODE_VOID,
    EMAIL_CODES,
    EMAIL_VERIFIED,
    email_code_tables,
)
from .store import CODE_DRAW_ATTEMPTS, EMAIL_CODE_LIFETIME_US, MAX_REDEEM_ATTEMPTS, EmailCodeStore
