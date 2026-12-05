# =============================================================================
# Behaviour tests for CompressionModel and the SerdeFormat trait contract:
# the three model values, their equality / inequality, and the trait surface
# (COMPRESSION_MODEL, name, detect_extension) read through a generic bound.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.serde_format import CompressionModel, SerdeFormat
from arrow.formats import Arrow, Csv, Jsonl, Parquet
from arrow.quote_styles import Excel, Posix, Rfc4180
from compression.compression_codecs import Snappy


def _model_value[F: SerdeFormat]() -> Int:
    return Int(F.COMPRESSION_MODEL.value)


def _is_external_only[F: SerdeFormat]() -> Bool:
    return F.COMPRESSION_MODEL == CompressionModel.ExternalOnly


def _name[F: SerdeFormat]() -> String:
    return String(F.name())


def _detects[F: SerdeFormat](path: String) -> Bool:
    return F.detect_extension(path)


def test_model_constant_values() raises:
    """The three models carry the stable values 0, 1 and 2."""
    assert_equal(Int(CompressionModel.InternalRequired.value), 0)
    assert_equal(Int(CompressionModel.ExternalOnly.value), 1)
    assert_equal(Int(CompressionModel.InternalOptional.value), 2)


def test_model_equality() raises:
    """A model equals itself and a freshly built model of the same value."""
    assert_true(
        CompressionModel.InternalRequired == CompressionModel.InternalRequired
    )
    assert_true(CompressionModel.ExternalOnly == CompressionModel(Int8(1)))
    assert_false(CompressionModel.ExternalOnly == CompressionModel.InternalOptional)


def test_model_inequality() raises:
    """Different models are unequal; the same model is not unequal to itself."""
    assert_true(CompressionModel.InternalRequired != CompressionModel.ExternalOnly)
    assert_true(CompressionModel.ExternalOnly != CompressionModel.InternalOptional)
    assert_false(CompressionModel.InternalOptional != CompressionModel(Int8(2)))


def test_model_copy_preserves_value() raises:
    """Copying a model keeps its value."""
    var a = CompressionModel.InternalOptional
    var b = a
    assert_equal(Int(b.value), 2)
    assert_true(a == b)


def test_formats_report_their_compression_model() raises:
    """Parquet owns its codec, Jsonl/Csv need a wrapper, Arrow allows both."""
    assert_equal(_model_value[Parquet[Snappy]](), 0)
    assert_equal(_model_value[Jsonl](), 1)
    assert_equal(_model_value[Csv[Rfc4180]](), 1)
    assert_equal(_model_value[Csv[Excel]](), 1)
    assert_equal(_model_value[Csv[Posix]](), 1)
    assert_equal(_model_value[Arrow[]](), 2)


def test_external_only_predicate_through_trait() raises:
    """The model comparison works on a trait-bound associated constant."""
    assert_true(_is_external_only[Jsonl]())
    assert_true(_is_external_only[Csv[Rfc4180]]())
    assert_false(_is_external_only[Parquet[Snappy]]())
    assert_false(_is_external_only[Arrow[]]())


def test_names_through_trait() raises:
    """name() is the short lowercase format name."""
    assert_equal(_name[Parquet[Snappy]](), "parquet")
    assert_equal(_name[Jsonl](), "jsonl")
    assert_equal(_name[Csv[Rfc4180]](), "csv")
    assert_equal(_name[Arrow[]](), "arrow")


def test_detect_extension_through_trait() raises:
    """detect_extension accepts the format's suffixes and refuses others."""
    assert_true(_detects[Parquet[Snappy]](String("a.parquet")))
    assert_true(_detects[Jsonl](String("a.ndjson")))
    assert_true(_detects[Csv[Rfc4180]](String("a.tsv")))
    assert_true(_detects[Arrow[]](String("a.feather")))
    assert_false(_detects[Parquet[Snappy]](String("a.csv")))
    assert_false(_detects[Jsonl](String("a.parquet")))
    assert_false(_detects[Csv[Rfc4180]](String("")))
    assert_false(_detects[Arrow[]](String("arrow")))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
