# =============================================================================
# app_record tests: a record that names a cloud provider or a cloud account is
#   refused with `cloud_field_refused`.
# =============================================================================
#
# What this file holds:
#   * every cloud word and every cloud pair of app_record/words.mojo is
#     refused as a member name at the root, as an app name, as a kind name and
#     as a setting name, with the pointer of the member at fault;
#   * names are split at `_`, `-` and a lowercase-to-uppercase step, so
#     `awsRegion`, `AWS_Region` and `google-cloud` are refused, while
#     `AWSRegion`, `laws`, `clouds`, `cloudaccount` and half a pair are not;
#   * a cloud member is refused at any depth, with its full pointer, even
#     inside an unknown member, and it is refused in place of `unknown_field`;
#   * the string value of an app, kind or setting `name` is checked, and no
#     other string is: descriptions, display names and URLs may mention a
#     cloud;
#   * the check runs after the duplicate, secret-field, setting-value and
#     secret-value checks and before the schema checks.
# =============================================================================

from std.testing import assert_equal

from app_record import (
    CLOUD_FIELD_REFUSED,
    DUPLICATE_KEY,
    INVALID_VALUE,
    MISSING_FIELD,
    RecordError,
    SECRET_FIELD_REFUSED,
    SECRET_VALUE_REFUSED,
    SETTING_VALUE_REFUSED,
    UNKNOWN_FIELD,
    parse_record,
)


def _words() -> List[String]:
    var w = List[String]()
    w.append(String("alibabacloud"))
    w.append(String("aliyun"))
    w.append(String("amazon"))
    w.append(String("amazonaws"))
    w.append(String("aws"))
    w.append(String("azure"))
    w.append(String("digitalocean"))
    w.append(String("gcloud"))
    w.append(String("gcp"))
    w.append(String("googlecloud"))
    w.append(String("ibmcloud"))
    return w^


def _pair_firsts() -> List[String]:
    var w = List[String]()
    w.append(String("alibaba"))
    w.append(String("cloud"))
    w.append(String("cloud"))
    w.append(String("cloud"))
    w.append(String("cloud"))
    w.append(String("cloud"))
    w.append(String("google"))
    w.append(String("ibm"))
    w.append(String("oracle"))
    return w^


def _pair_seconds() -> List[String]:
    var w = List[String]()
    w.append(String("cloud"))
    w.append(String("account"))
    w.append(String("project"))
    w.append(String("provider"))
    w.append(String("subscription"))
    w.append(String("tenant"))
    w.append(String("cloud"))
    w.append(String("cloud"))
    w.append(String("cloud"))
    return w^


def _kind(name: String) -> String:
    return (
        '[{"name":"' + name + '","default_severity":"error",'
        '"description":"A nightly export did not finish."}]'
    )


def _setting(name: String, type: String) -> String:
    return (
        '[{"name":"' + name + '","type":"' + type + '","required":true,'
        '"description":"The database password in the secret store."}]'
    )


def _record(
    name: String = "ledger",
    root_extra: String = "",
    kinds: String = "",
    settings: String = "",
    environment_id: String = "demo",
    display_name: String = "Ledger",
    description: String = "Expense reports and approvals.",
    url: String = "https://ledger.demo.example/",
) -> String:
    # The canonical record with the given members changed; `root_extra` is
    # members spliced in after `name`, each ending in a comma.
    var kinds_text = kinds if kinds != "" else _kind("export_failed")
    var settings_text = (
        settings if settings != "" else _setting("database_password_ref", "secret_ref")
    )
    return (
        '{"name":"' + name + '","environment_id":"' + environment_id + '",'
        + root_extra
        + '"organization_id":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",'
        '"display_name":"' + display_name + '","description":"' + description + '",'
        '"url":"' + url + '",'
        '"owner":{"person":"0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"},'
        '"auth":{"credential_keys":[{"kty":"EC","crv":"P-256",'
        '"x":"f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU",'
        '"y":"x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0"}]},'
        '"notification_kinds":' + kinds_text + ','
        '"health_url":"https://ledger.demo.example/healthz",'
        '"status_url":"https://ledger.demo.example/status",'
        '"settings":' + settings_text + '}'
    )


def _refusal(text: String) raises -> RecordError:
    try:
        _ = parse_record(text)
    except e:
        return e.copy()
    raise Error("the record was accepted")


def _expect(text: String, code: StaticString, field: String) raises:
    var e = _refusal(text)
    assert_equal(e.code, String(code))
    assert_equal(e.field, field)


def _member(name: String) -> String:
    return '"' + name + '":"x",'


def _cloud_member(name: String) raises:
    _expect(_record(root_extra=_member(name)), CLOUD_FIELD_REFUSED, "/" + name)


def _accepted_setting(name: String) raises:
    _ = parse_record(_record(settings=_setting(name, "string")))


def test_the_baseline_record_is_accepted() raises:
    _ = parse_record(_record())


def test_every_cloud_word_as_a_member_name_is_refused() raises:
    var w = _words()
    for i in range(len(w)):
        _cloud_member(w[i])


def test_every_cloud_pair_as_a_member_name_is_refused() raises:
    var a = _pair_firsts()
    var b = _pair_seconds()
    for i in range(len(a)):
        _cloud_member(a[i] + "_" + b[i])
        _cloud_member(a[i] + "-" + b[i])


def test_every_cloud_word_as_an_app_name_is_refused() raises:
    var w = _words()
    for i in range(len(w)):
        _expect(_record(name=w[i]), CLOUD_FIELD_REFUSED, "/name")


def test_every_cloud_pair_as_an_app_name_is_refused() raises:
    var a = _pair_firsts()
    var b = _pair_seconds()
    for i in range(len(a)):
        _expect(_record(name=a[i] + "-" + b[i]), CLOUD_FIELD_REFUSED, "/name")


def test_every_cloud_word_and_pair_as_a_kind_name_is_refused() raises:
    var w = _words()
    for i in range(len(w)):
        _expect(
            _record(kinds=_kind(w[i])),
            CLOUD_FIELD_REFUSED,
            "/notification_kinds/0/name",
        )
    var a = _pair_firsts()
    var b = _pair_seconds()
    for i in range(len(a)):
        _expect(
            _record(kinds=_kind(a[i] + "_" + b[i])),
            CLOUD_FIELD_REFUSED,
            "/notification_kinds/0/name",
        )


def test_every_cloud_word_and_pair_as_a_setting_name_is_refused() raises:
    var w = _words()
    for i in range(len(w)):
        _expect(
            _record(settings=_setting(w[i], "string")),
            CLOUD_FIELD_REFUSED,
            "/settings/0/name",
        )
    var a = _pair_firsts()
    var b = _pair_seconds()
    for i in range(len(a)):
        _expect(
            _record(settings=_setting(a[i] + "_" + b[i], "string")),
            CLOUD_FIELD_REFUSED,
            "/settings/0/name",
        )


def test_aws_account_id_is_a_cloud_field_not_an_unknown_field() raises:
    _expect(
        _record(root_extra='"aws_account_id":"123456789012",'),
        CLOUD_FIELD_REFUSED,
        "/aws_account_id",
    )


def test_named_examples_of_cloud_members_are_refused() raises:
    _cloud_member("awsRegion")
    _cloud_member("gcp_project")
    _cloud_member("azure")
    _cloud_member("cloud_provider")
    _cloud_member("cloud_account_id")
    _cloud_member("googleCloud")
    _cloud_member("GoogleCloud")
    _cloud_member("Aws")
    _cloud_member("AWS_Region")
    _cloud_member("ALIBABA_CLOUD")
    _cloud_member("myAws")


def test_member_refusal_message_is_exact() raises:
    var e = _refusal(_record(root_extra='"aws_account_id":"x",'))
    assert_equal(
        e.message,
        "the member's name names a cloud provider or a cloud account; a record says"
        " where an app is, not how it was deployed",
    )


def test_name_refusal_message_is_exact() raises:
    var e = _refusal(_record(name="aws-billing"))
    assert_equal(e.code, "cloud_field_refused")
    assert_equal(e.field, "/name")
    assert_equal(
        e.message,
        "the name names a cloud provider or a cloud account; a record says where an"
        " app is, not how it was deployed",
    )


def test_app_name_aws_billing_is_refused_at_name() raises:
    _expect(_record(name="aws-billing"), CLOUD_FIELD_REFUSED, "/name")


def test_kind_named_gcp_quota_exceeded_is_refused() raises:
    _expect(
        _record(kinds=_kind("gcp_quota_exceeded")),
        CLOUD_FIELD_REFUSED,
        "/notification_kinds/0/name",
    )


def test_setting_named_azure_tenant_is_refused() raises:
    _expect(
        _record(settings=_setting("azure_tenant", "string")),
        CLOUD_FIELD_REFUSED,
        "/settings/0/name",
    )


def test_cloud_kind_name_in_a_later_item_points_at_that_item() raises:
    var kinds = (
        '[{"name":"export_failed","default_severity":"error","description":"d"},'
        '{"name":"gcp_quota_exceeded","default_severity":"error","description":"d"}]'
    )
    _expect(_record(kinds=kinds), CLOUD_FIELD_REFUSED, "/notification_kinds/1/name")


def test_cloud_setting_name_in_a_later_item_points_at_that_item() raises:
    var settings = (
        '[{"name":"retries","type":"integer","required":true,"description":"d"},'
        '{"name":"aws_region","type":"string","required":true,"description":"d"}]'
    )
    _expect(_record(settings=settings), CLOUD_FIELD_REFUSED, "/settings/1/name")


def test_cloud_word_in_an_unknown_object_is_refused_with_its_full_pointer() raises:
    _expect(
        _record(root_extra='"extra":{"inner":{"aws":1}},'),
        CLOUD_FIELD_REFUSED,
        "/extra/inner/aws",
    )


def test_cloud_word_in_an_object_inside_an_array_is_refused() raises:
    _expect(
        _record(root_extra='"extra":[1,{"gcp_zone":"z"}],'),
        CLOUD_FIELD_REFUSED,
        "/extra/1/gcp_zone",
    )


def test_cloud_pointer_escapes_slash_in_the_parent_member() raises:
    _expect(
        _record(root_extra='"a/b":{"aws":1},'),
        CLOUD_FIELD_REFUSED,
        "/a~1b/aws",
    )


def test_cloud_member_inside_owner_auth_and_a_kind_is_refused() raises:
    var owner = _record().replace(
        '"owner":{"person"', '"owner":{"aws_account":"x","person"'
    )
    _expect(owner, CLOUD_FIELD_REFUSED, "/owner/aws_account")
    var auth = _record().replace(
        '"auth":{"credential_keys"', '"auth":{"azure":"x","credential_keys"'
    )
    _expect(auth, CLOUD_FIELD_REFUSED, "/auth/azure")
    var kind = _record(
        kinds=(
            '[{"name":"export_failed","gcp_zone":"z","default_severity":"error",'
            '"description":"d"}]'
        )
    )
    _expect(kind, CLOUD_FIELD_REFUSED, "/notification_kinds/0/gcp_zone")


def test_names_that_hold_no_cloud_word_are_accepted() raises:
    var names = List[String]()
    names.append(String("cloud"))
    names.append(String("clouds"))
    names.append(String("laws"))
    names.append(String("cloud_region"))
    names.append(String("google_maps_url"))
    names.append(String("google"))
    names.append(String("ibm"))
    names.append(String("oracle"))
    names.append(String("alibaba"))
    names.append(String("account"))
    names.append(String("project"))
    names.append(String("provider"))
    names.append(String("subscription"))
    names.append(String("tenant"))
    names.append(String("account_cloud"))
    names.append(String("cloud_x_account"))
    names.append(String("cloudaccount"))
    names.append(String("aws2"))
    names.append(String("gcpx"))
    for i in range(len(names)):
        _accepted_setting(names[i])
        _ = parse_record(_record(kinds=_kind(names[i])))
    _ = parse_record(_record(name="laws"))
    _ = parse_record(_record(name="clouds"))
    _ = parse_record(_record(name="cloud"))
    _ = parse_record(_record(name="google-maps"))
    _ = parse_record(_record(name="account-cloud"))


def test_cloud_word_run_together_with_capitals_is_not_split() raises:
    # `AWSRegion` has no lowercase-to-uppercase step, so it is one word.
    _expect(_record(root_extra=_member("AWSRegion")), UNKNOWN_FIELD, "/AWSRegion")
    # `cloud.account` has no separator the splitter knows.
    _expect(_record(root_extra=_member("cloud.account")), UNKNOWN_FIELD, "/cloud.account")
    _expect(_record(root_extra=_member("laws")), UNKNOWN_FIELD, "/laws")
    _expect(_record(root_extra=_member("clouds")), UNKNOWN_FIELD, "/clouds")
    _expect(_record(root_extra=_member("cloud_region")), UNKNOWN_FIELD, "/cloud_region")
    _expect(_record(root_extra=_member("google_maps_url")), UNKNOWN_FIELD, "/google_maps_url")


def test_a_cloud_name_value_in_an_unknown_object_is_not_checked() raises:
    _expect(
        _record(root_extra='"extra":{"name":"aws"},'),
        UNKNOWN_FIELD,
        "/extra",
    )


def test_free_text_and_urls_may_mention_a_cloud() raises:
    _ = parse_record(_record(description="Runs on AWS and Google Cloud and Azure."))
    _ = parse_record(_record(display_name="AWS Billing"))
    _ = parse_record(_record(url="https://ledger.s3.amazonaws.com/"))
    _ = parse_record(
        _record().replace(
            "A nightly export did not finish.", "Export to AWS S3 failed."
        )
    )
    _ = parse_record(
        _record().replace(
            "The database password in the secret store.",
            "The gcp project password in Azure Key Vault.",
        )
    )


def test_a_secret_looking_member_wins_over_an_earlier_cloud_member() raises:
    _expect(
        _record(root_extra='"aws_account_id":"x","client_secret":"y",'),
        SECRET_FIELD_REFUSED,
        "/client_secret",
    )


def test_a_secret_looking_member_wins_over_a_cloud_app_name() raises:
    _expect(
        _record(name="aws-billing", root_extra='"password":"x",'),
        SECRET_FIELD_REFUSED,
        "/password",
    )


def test_a_duplicate_key_wins_over_a_cloud_member() raises:
    _expect(
        _record(root_extra='"aws":1,"aws":2,'),
        DUPLICATE_KEY,
        "/aws",
    )


def test_a_setting_value_wins_over_a_cloud_setting_name() raises:
    var settings = (
        '[{"name":"azure_tenant","type":"string","required":true,'
        '"description":"d","default":"x"}]'
    )
    _expect(_record(settings=settings), SETTING_VALUE_REFUSED, "/settings/0/default")


def test_a_credential_looking_value_wins_over_an_earlier_cloud_member() raises:
    _expect(
        _record(
            root_extra='"aws":"x","note":"-----BEGIN PRIVATE KEY-----",'
        ),
        SECRET_VALUE_REFUSED,
        "/note",
    )


def test_a_cloud_member_wins_over_an_unknown_member_before_it() raises:
    _expect(
        _record(root_extra='"zzz":1,"gcp_project":"p",'),
        CLOUD_FIELD_REFUSED,
        "/gcp_project",
    )


def test_a_cloud_member_wins_over_a_schema_error_in_an_earlier_member() raises:
    _expect(
        _record(environment_id="Not Valid", root_extra='"awsRegion":"x",'),
        CLOUD_FIELD_REFUSED,
        "/awsRegion",
    )


def test_a_cloud_member_wins_over_a_missing_member() raises:
    var e = _refusal('{"name":"ledger","awsRegion":"x"}')
    assert_equal(e.code, "cloud_field_refused")
    assert_equal(e.field, "/awsRegion")


def test_a_cloud_app_name_wins_over_an_invalid_app_name() raises:
    # Upper case breaks the name grammar, but the cloud
    # check runs first.
    _expect(_record(name="AWS-Billing"), CLOUD_FIELD_REFUSED, "/name")


def test_the_schema_error_is_reported_when_no_cloud_name_is_present() raises:
    _expect(_record(environment_id="Not Valid"), INVALID_VALUE, "/environment_id")
    _expect('{"name":"ledger"}', MISSING_FIELD, "/environment_id")


def main() raises:
    test_the_baseline_record_is_accepted()
    test_every_cloud_word_as_a_member_name_is_refused()
    test_every_cloud_pair_as_a_member_name_is_refused()
    test_every_cloud_word_as_an_app_name_is_refused()
    test_every_cloud_pair_as_an_app_name_is_refused()
    test_every_cloud_word_and_pair_as_a_kind_name_is_refused()
    test_every_cloud_word_and_pair_as_a_setting_name_is_refused()
    test_aws_account_id_is_a_cloud_field_not_an_unknown_field()
    test_named_examples_of_cloud_members_are_refused()
    test_member_refusal_message_is_exact()
    test_name_refusal_message_is_exact()
    test_app_name_aws_billing_is_refused_at_name()
    test_kind_named_gcp_quota_exceeded_is_refused()
    test_setting_named_azure_tenant_is_refused()
    test_cloud_kind_name_in_a_later_item_points_at_that_item()
    test_cloud_setting_name_in_a_later_item_points_at_that_item()
    test_cloud_word_in_an_unknown_object_is_refused_with_its_full_pointer()
    test_cloud_word_in_an_object_inside_an_array_is_refused()
    test_cloud_pointer_escapes_slash_in_the_parent_member()
    test_cloud_member_inside_owner_auth_and_a_kind_is_refused()
    test_names_that_hold_no_cloud_word_are_accepted()
    test_cloud_word_run_together_with_capitals_is_not_split()
    test_a_cloud_name_value_in_an_unknown_object_is_not_checked()
    test_free_text_and_urls_may_mention_a_cloud()
    test_a_secret_looking_member_wins_over_an_earlier_cloud_member()
    test_a_secret_looking_member_wins_over_a_cloud_app_name()
    test_a_duplicate_key_wins_over_a_cloud_member()
    test_a_setting_value_wins_over_a_cloud_setting_name()
    test_a_credential_looking_value_wins_over_an_earlier_cloud_member()
    test_a_cloud_member_wins_over_an_unknown_member_before_it()
    test_a_cloud_member_wins_over_a_schema_error_in_an_earlier_member()
    test_a_cloud_member_wins_over_a_missing_member()
    test_a_cloud_app_name_wins_over_an_invalid_app_name()
    test_the_schema_error_is_reported_when_no_cloud_name_is_present()
    print("PASS app_record test_cloud_refusals")
