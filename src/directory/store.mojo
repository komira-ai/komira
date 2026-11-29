# =============================================================================
# directory/store.mojo -- users, organizations and memberships on any db
#   `Database`.
# =============================================================================
#
# `DirectoryStore[DB]` owns one `Database` and uses only its transaction verbs
# and structured operations. Ids and times come from the caller: the store
# reads no clock and draws no randomness.
#
# Users. `create_user` refuses an email another user holds, matched exactly as
# stored (no normalization), before it inserts; it also refuses an id that
# exists. The email column is UNIQUE as well (migrations.mojo).
#
# Memberships. One row per (org, user) with one Role. `add_member` never
# changes a membership that exists, so it can never demote anyone. A user with
# no row in an organization gets nothing from it: `get_membership` answers
# None, and `change_role` and `remove_member` answer NOT_MEMBER without
# writing.
#
# THE LAST-ADMIN GUARD. An organization that has an admin keeps at least one:
# `change_role` and `remove_member` refuse, with LAST_ADMIN, to demote or
# remove its only admin, and a member leaving is `remove_member` of
# themselves. Admins are counted from the membership rows, never from the
# organization's owner column. Each call runs in one transaction:
#
#   1. read the organization's version
#   2. read its memberships and count the admins
#   3. refuse LAST_ADMIN, or answer NOT_MEMBER, without writing
#   4. move the organization's version by one, guarded on the value of step 1
#   5. write the membership, guarded on the role read in step 2
#   6. commit
#
# Every call that can lower the number of admins moves the version (4), so
# when two such calls run at once only one of them passes its guard; the
# other rolls back and starts again from step 1, where it counts what the
# first committed. Reading the version before the memberships is what makes
# this hold under READ COMMITTED: a commit that lands after step 1 has moved
# the version, so step 4 refuses whatever step 2 saw. `add_member` does not
# move the version: adding a row cannot lower the count, and neither does a
# change to the role the member already holds, which answers DONE and writes
# nothing. A call that loses
# its guard GUARD_ATTEMPTS times answers CONFLICT and has written nothing.
#
# On a backend with no multi-statement transaction (a document store), step 4
# is still one atomic compare-and-set, but a second call can read the
# memberships between the first call's steps 4 and 5. The guard holds there
# only with one writer of an organization's memberships at a time.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Database, DbColVal, DbValue, Filter, Order, Pred, Uuid

from directory.errors import ERR_EMAIL_TAKEN, ERR_ORG_EXISTS, ERR_USER_EXISTS
from directory.role import Role
from directory.rows import (
    Membership,
    Organization,
    User,
    check_tier,
    membership_from_row,
    membership_to_row,
    organization_from_row,
    organization_to_row,
    user_from_row,
    user_to_row,
)
from directory.schema import (
    MEMBERSHIPS,
    ORGANIZATIONS,
    USERS,
    membership_cols,
    organization_cols,
    user_cols,
)

# How many times a guarded call starts again after a concurrent change before
# it answers CONFLICT.
comptime GUARD_ATTEMPTS: Int = 3


struct MemberChange(ImplicitlyCopyable, Movable, Writable):
    """What `change_role` or `remove_member` did."""

    var _code: Int

    def __init__(out self, *, _code: Int):
        self._code = _code

    @staticmethod
    def done() -> MemberChange:
        """The membership has the new role, or is removed. A role change to
        the role the member already holds is done and writes nothing."""
        return MemberChange(_code=0)

    @staticmethod
    def not_member() -> MemberChange:
        """The user has no membership in the organization (or the
        organization does not exist); nothing was written."""
        return MemberChange(_code=1)

    @staticmethod
    def last_admin() -> MemberChange:
        """Refused: the member is the organization's only admin."""
        return MemberChange(_code=2)

    @staticmethod
    def conflict() -> MemberChange:
        """Refused: concurrent changes won the guard every attempt; nothing
        was written."""
        return MemberChange(_code=3)

    def name(self) -> String:
        if self._code == 0:
            return String("done")
        if self._code == 1:
            return String("not_member")
        if self._code == 2:
            return String("last_admin")
        return String("conflict")

    def __eq__(self, other: MemberChange) -> Bool:
        return self._code == other._code

    def __ne__(self, other: MemberChange) -> Bool:
        return self._code != other._code

    def write_to[W: Writer, //](self, mut writer: W):
        writer.write(self.name())


def _uuid(id: Uuid) -> DbValue:
    return DbValue.uuid(id.bytes())


def _key(org: Uuid, user_id: Uuid) -> List[Pred]:
    var key = List[Pred]()
    key.append(Pred.eq(String("org"), _uuid(org)))
    key.append(Pred.eq(String("user_id"), _uuid(user_id)))
    return key^


def _no_limit() -> Optional[UInt32]:
    return Optional[UInt32]()


@fieldwise_init
struct _Seen(Copyable, Movable):
    """What a guarded call read in steps 1 and 2."""

    var version: Int64
    var target: Optional[Role]
    var admins: Int


struct DirectoryStore[DB: Database](Movable):
    """Users, organizations and memberships over one `Database` (see the
    module header). Owns the database by value."""

    var _db: Self.DB

    def __init__(out self, var db: Self.DB):
        self._db = db^

    def database(ref self) -> ref [self._db] Self.DB:
        """Borrow the database, to run several calls in one transaction."""
        return self._db

    def into_database(deinit self) -> Self.DB:
        """Hand the database back."""
        return self._db^

    # ---- users --------------------------------------------------------------

    def create_user[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        id: Uuid,
        email: String,
        display_name: String,
        now_us: Int64,
    ) raises -> User:
        """Insert a user at version 1. Raises ERR_EMAIL_TAKEN when another
        user holds `email` exactly, and ERR_USER_EXISTS when `id` exists; in
        both cases nothing is written. A user with the same email inserted
        by another connection after the check is refused by the column's
        `UNIQUE` constraint, and the backend's error is raised."""
        if self.get_user_by_email[RT](reactor, email):
            raise Error(String(ERR_EMAIL_TAKEN))
        var user = User(
            id=id,
            email=String(email),
            display_name=String(display_name),
            created_at=now_us,
            updated_at=now_us,
            version=Int64(1),
        )
        var won = self._db.create_if_absent[RT](
            reactor, String(USERS), String("id"), _uuid(id), user_cols(), user_to_row(user)
        )
        if not won:
            raise Error(String(ERR_USER_EXISTS))
        return user^

    def get_user[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], id: Uuid) raises -> Optional[User]:
        var got = self._db.get_by_key[RT](reactor, String(USERS), user_cols(), String("id"), _uuid(id))
        if not got:
            return Optional[User]()
        return Optional[User](user_from_row(got.take()))

    def get_user_by_email[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], email: String) raises -> Optional[User]:
        """The user whose email is exactly `email` (no normalization)."""
        var order = List[Order]()
        order.append(Order.asc(String("id")))
        var rows = self._db.query_rows[RT](
            reactor,
            String(USERS),
            user_cols(),
            Filter.just(Pred.eq(String("email"), DbValue.text(String(email)))),
            order^,
            _no_limit(),
        )
        if rows.__len__() == 0:
            return Optional[User]()
        return Optional[User](user_from_row(rows.row(0)))

    def update_display_name[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        id: Uuid,
        display_name: String,
        now_us: Int64,
    ) raises -> Bool:
        """Set the display name, stamp `updated_at` and move the version by
        one. False when there is no user `id`. The email is not touched."""
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("display_name"), DbValue.text(String(display_name))))
        updates.append(DbColVal.bind(String("updated_at"), DbValue.int8(now_us)))
        var n = self._db.conditional_update[RT](
            reactor,
            String(USERS),
            Filter.just(Pred.eq(String("id"), _uuid(id))),
            updates^,
            False,
            Optional[String](String("version")),
            List[String](),
        )
        return n > 0

    # ---- organizations ------------------------------------------------------

    def create_org[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        id: Uuid,
        name: String,
        slug: String,
        tier: Int,
        owner_user_id: Optional[Uuid],
        now_us: Int64,
    ) raises -> Organization:
        """Insert an organization at version 1. Raises ERR_UNKNOWN_TIER for a
        tier that is not a TIER_*, and ERR_ORG_EXISTS when `id` exists; in
        both cases nothing is written. The slug is stored as given; a slug
        another organization holds is refused by its UNIQUE column."""
        check_tier(tier)
        var org = Organization(
            id=id,
            name=String(name),
            slug=String(slug),
            tier=tier,
            owner_user_id=owner_user_id.copy(),
            created_at=now_us,
            updated_at=now_us,
            version=Int64(1),
        )
        var won = self._db.create_if_absent[RT](
            reactor,
            String(ORGANIZATIONS),
            String("id"),
            _uuid(id),
            organization_cols(),
            organization_to_row(org),
        )
        if not won:
            raise Error(String(ERR_ORG_EXISTS))
        return org^

    def get_org[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], id: Uuid) raises -> Optional[Organization]:
        var got = self._db.get_by_key[RT](
            reactor, String(ORGANIZATIONS), organization_cols(), String("id"), _uuid(id)
        )
        if not got:
            return Optional[Organization]()
        return Optional[Organization](organization_from_row(got.take()))

    # ---- memberships --------------------------------------------------------

    def add_member[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        org: Uuid,
        user_id: Uuid,
        role: Role,
        now_us: Int64,
    ) raises -> Bool:
        """Give `user_id` `role` in `org`. False, and nothing changes, when
        the user is already a member (whatever their role)."""
        var m = Membership(org=org, user_id=user_id, role=role, created_at=now_us, updated_at=now_us)
        var conflict = List[String]()
        conflict.append(String("org"))
        conflict.append(String("user_id"))
        return self._db.create_if_absent_composite[RT](
            reactor, String(MEMBERSHIPS), conflict^, membership_cols(), membership_to_row(m)
        )

    def get_membership[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], org: Uuid, user_id: Uuid) raises -> Optional[Membership]:
        """The user's membership in `org`; None for a non-member. Raises
        ERR_UNKNOWN_ROLE on a stored ordinal it does not know."""
        var rows = self._db.query_rows[RT](
            reactor,
            String(MEMBERSHIPS),
            membership_cols(),
            Filter.all_of(_key(org, user_id)),
            List[Order](),
            _no_limit(),
        )
        if rows.__len__() == 0:
            return Optional[Membership]()
        return Optional[Membership](membership_from_row(rows.row(0)))

    def members_of[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], org: Uuid) raises -> List[Membership]:
        """Every membership of `org`, by user id."""
        return self._memberships[RT](reactor, Pred.eq(String("org"), _uuid(org)), String("user_id"))

    def memberships_of_user[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], user_id: Uuid) raises -> List[Membership]:
        """Every membership of `user_id`, by organization id."""
        return self._memberships[RT](reactor, Pred.eq(String("user_id"), _uuid(user_id)), String("org"))

    def _memberships[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], var where: Pred, by: String) raises -> List[Membership]:
        var order = List[Order]()
        order.append(Order.asc(String(by)))
        var rows = self._db.query_rows[RT](
            reactor, String(MEMBERSHIPS), membership_cols(), Filter.just(where^), order^, _no_limit()
        )
        var out = List[Membership]()
        for i in range(rows.__len__()):
            out.append(membership_from_row(rows.row(i)))
        return out^

    # ---- the last-admin guard -----------------------------------------------

    def change_role[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        org: Uuid,
        user_id: Uuid,
        role: Role,
        now_us: Int64,
    ) raises -> MemberChange:
        """Give the member `role`, unless that leaves `org` with no admin
        (LAST_ADMIN). NOT_MEMBER for a user with no membership in `org`."""
        for _ in range(GUARD_ATTEMPTS):
            self._db.begin[RT](reactor)
            try:
                var seen = self._read_guard[RT](reactor, org, user_id)
                if not seen:
                    self._db.rollback[RT](reactor)
                    return MemberChange.not_member()
                var s = seen.take()
                var old = s.target.value()
                if old == role:
                    self._db.rollback[RT](reactor)
                    return MemberChange.done()
                if old.is_admin() and s.admins <= 1:
                    self._db.rollback[RT](reactor)
                    return MemberChange.last_admin()
                if not self._move_version[RT](reactor, org, s.version):
                    self._db.rollback[RT](reactor)
                    continue
                var guard = _key(org, user_id)
                guard.append(Pred.eq(String("role_int"), DbValue.int8(Int64(old.to_int()))))
                var updates = List[DbColVal]()
                updates.append(DbColVal.bind(String("role_int"), DbValue.int8(Int64(role.to_int()))))
                updates.append(DbColVal.bind(String("updated_at"), DbValue.int8(now_us)))
                var n = self._db.conditional_update[RT](
                    reactor,
                    String(MEMBERSHIPS),
                    Filter.all_of(guard^),
                    updates^,
                    False,
                    Optional[String](),
                    List[String](),
                )
                if n != 1:
                    self._db.rollback[RT](reactor)
                    continue
                self._db.commit[RT](reactor)
                return MemberChange.done()
            except e:
                self._db.rollback[RT](reactor)
                raise e^
        return MemberChange.conflict()

    def remove_member[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], org: Uuid, user_id: Uuid) raises -> MemberChange:
        """Remove the membership, unless it is the only admin's (LAST_ADMIN).
        A member leaving is this call on themselves. NOT_MEMBER, with nothing
        written, for a user with no membership, so a second removal is a
        no-op. The user row is kept."""
        for _ in range(GUARD_ATTEMPTS):
            self._db.begin[RT](reactor)
            try:
                var seen = self._read_guard[RT](reactor, org, user_id)
                if not seen:
                    self._db.rollback[RT](reactor)
                    return MemberChange.not_member()
                var s = seen.take()
                var old = s.target.value()
                if old.is_admin() and s.admins <= 1:
                    self._db.rollback[RT](reactor)
                    return MemberChange.last_admin()
                if not self._move_version[RT](reactor, org, s.version):
                    self._db.rollback[RT](reactor)
                    continue
                var guard = _key(org, user_id)
                guard.append(Pred.eq(String("role_int"), DbValue.int8(Int64(old.to_int()))))
                var n = self._db.delete_where[RT](reactor, String(MEMBERSHIPS), Filter.all_of(guard^))
                if n != 1:
                    self._db.rollback[RT](reactor)
                    continue
                self._db.commit[RT](reactor)
                return MemberChange.done()
            except e:
                self._db.rollback[RT](reactor)
                raise e^
        return MemberChange.conflict()

    def _read_guard[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], org: Uuid, user_id: Uuid) raises -> Optional[_Seen]:
        """Steps 1 and 2: the organization's version, then the target's role
        and the number of admins. None when the organization or the target's
        membership does not exist."""
        var got = self._db.get_by_key[RT](
            reactor, String(ORGANIZATIONS), organization_cols(), String("id"), _uuid(org)
        )
        if not got:
            return Optional[_Seen]()
        var version = organization_from_row(got.take()).version
        var members = self.members_of[RT](reactor, org)
        var target = Optional[Role]()
        var admins = 0
        for i in range(len(members)):
            if members[i].role.is_admin():
                admins += 1
            if members[i].user_id == user_id:
                target = Optional[Role](members[i].role)
        if not target:
            return Optional[_Seen]()
        return Optional[_Seen](_Seen(version=version, target=target^, admins=admins))

    def _move_version[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], org: Uuid, seen: Int64) raises -> Bool:
        """Step 4: the organization's version from `seen` to `seen + 1`.
        False when another call moved it first."""
        var guard = List[Pred]()
        guard.append(Pred.eq(String("id"), _uuid(org)))
        guard.append(Pred.eq(String("version"), DbValue.int8(seen)))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("version"), DbValue.int8(seen + 1)))
        var n = self._db.conditional_update[RT](
            reactor,
            String(ORGANIZATIONS),
            Filter.all_of(guard^),
            updates^,
            False,
            Optional[String](),
            List[String](),
        )
        return n == 1
