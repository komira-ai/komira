# =============================================================================
# xml_bodies.mojo -- the XML documents of S3's answers and requests
# =============================================================================
#
# Answers, each the prolog then one root element in S3's namespace
# (`http://s3.amazonaws.com/doc/2006-03-01/`), written with xml's XmlWriter
# (which escapes text): InitiateMultipartUploadResult,
# CompleteMultipartUploadResult, CopyObjectResult and DeleteResult. An ETag
# is written as the store gave it (with its quotes). The listing's document
# is listing.mojo's.
#
# Requests, read with xml's parser, elements matched by local name (S3's
# clients send the namespace, some do not):
#   Delete                   `Object`s each with a non-empty `Key`, at most
#                            1000, and an optional `Quiet` of true or false;
#                            a `VersionId` is NotImplemented (no versions).
#   CompleteMultipartUpload  `Part`s each with a `PartNumber` from 1 to
#                            10000 and an `ETag`, numbers strictly rising
#                            (else 400 InvalidPartOrder).
# A document that does not parse, or is not one of these, is 400
# MalformedXML.
# =============================================================================

from objectstore.refined_store import CompletedPart, MULTIPART_MAX_PARTS
from xml import XmlNode, XmlWriter, parse_xml

from .s3_error import S3Error, XML_PROLOG

comptime S3_XMLNS = "http://s3.amazonaws.com/doc/2006-03-01/"
comptime DELETE_OBJECTS_MAX_KEYS = 1000
"""The most keys one DeleteObjects names, as S3 allows."""

comptime _MALFORMED = (
    "The XML you provided was not well-formed or did not validate against our published schema"
)


def start_root(mut w: XmlWriter, name: String) raises:
    """Open the root element `name` in S3's namespace."""
    w.start_element(name)
    w.attr("xmlns", S3_XMLNS)


def element(mut w: XmlWriter, name: String, text: String) raises:
    """One element holding `text`."""
    w.start_element(name)
    w.text(text)
    w.end_element()


def finish_document(mut w: XmlWriter) raises -> String:
    return String(XML_PROLOG) + w.finish()


def initiate_document(bucket: String, key: String, upload_id: String) raises -> String:
    var w = XmlWriter()
    start_root(w, "InitiateMultipartUploadResult")
    element(w, "Bucket", bucket)
    element(w, "Key", key)
    element(w, "UploadId", upload_id)
    w.end_element()
    return finish_document(w)


def complete_document(bucket: String, key: String, etag: String) raises -> String:
    var w = XmlWriter()
    start_root(w, "CompleteMultipartUploadResult")
    element(w, "Location", String("/") + bucket + "/" + key)
    element(w, "Bucket", bucket)
    element(w, "Key", key)
    element(w, "ETag", etag)
    w.end_element()
    return finish_document(w)


def copy_document(etag: String) raises -> String:
    var w = XmlWriter()
    start_root(w, "CopyObjectResult")
    element(w, "ETag", etag)
    w.end_element()
    return finish_document(w)


@fieldwise_init
struct DeleteOutcome(Copyable, Movable):
    """What happened to one key of a DeleteObjects: deleted when `code` is
    empty, else refused with S3's `code` and `message`."""

    var key: String
    var code: String
    var message: String


def delete_result_document(outcomes: List[DeleteOutcome], quiet: Bool) raises -> String:
    """The DeleteResult: a `Deleted` per key deleted (none when `quiet`), an
    `Error` per key refused, in the order asked."""
    var w = XmlWriter()
    start_root(w, "DeleteResult")
    for o in outcomes:
        if o.code.byte_length() == 0:
            if quiet:
                continue
            w.start_element("Deleted")
            element(w, "Key", o.key)
            w.end_element()
        else:
            w.start_element("Error")
            element(w, "Key", o.key)
            element(w, "Code", o.code)
            element(w, "Message", o.message)
            w.end_element()
    w.end_element()
    return finish_document(w)


def _malformed() -> S3Error:
    return S3Error(String("MalformedXML"), String(_MALFORMED))


def _root(body: List[UInt8], name: String) raises S3Error -> XmlNode:
    var root: XmlNode
    try:
        root = parse_xml(StringSlice(from_utf8=Span(body)))
    except:
        raise _malformed()
    if root.local != name:
        raise _malformed()
    return root^


def _child_text(node: XmlNode, name: String) raises S3Error -> String:
    """The trimmed text of the one child `name` of `node`; MalformedXML when
    it has none or several."""
    var at = node.children_named(name)
    if len(at) != 1:
        raise _malformed()
    return node.children[at[0]].trimmed_text()


struct DeleteRequest(Movable):
    """A DeleteObjects document: its keys, in order, and Quiet."""

    var keys: List[String]
    var quiet: Bool

    def __init__(out self, var keys: List[String], quiet: Bool):
        self.keys = keys^
        self.quiet = quiet


def parse_delete(body: List[UInt8]) raises S3Error -> DeleteRequest:
    """The Delete document of a DeleteObjects (module header)."""
    var root = _root(body, String("Delete"))
    var quiet = False
    if root.has_child("Quiet"):
        var q = _child_text(root, String("Quiet")).lower()
        if q == "true":
            quiet = True
        elif q != "false":
            raise _malformed()
    var objects = root.children_named("Object")
    if len(objects) == 0 or len(objects) > DELETE_OBJECTS_MAX_KEYS:
        raise _malformed()
    var keys = List[String]()
    for i in objects:
        ref obj = root.children[i]
        if obj.has_child("VersionId"):
            raise S3Error.not_implemented(String("object versions"))
        var key = _child_text(obj, String("Key"))
        if key.byte_length() == 0:
            raise _malformed()
        keys.append(key^)
    return DeleteRequest(keys^, quiet)


def parse_complete(body: List[UInt8]) raises S3Error -> List[CompletedPart]:
    """The CompleteMultipartUpload document's parts (module header)."""
    var root = _root(body, String("CompleteMultipartUpload"))
    var at = root.children_named("Part")
    if len(at) == 0:
        raise _malformed()
    var parts = List[CompletedPart]()
    var last = 0
    for i in at:
        ref p = root.children[i]
        var number_text = _child_text(p, String("PartNumber"))
        var number = _small_int(number_text)
        if number < 1 or number > MULTIPART_MAX_PARTS:
            raise _malformed()
        if number <= last:
            raise S3Error(
                String("InvalidPartOrder"),
                String("The list of parts was not in ascending order. The parts list must be specified in order of the part number."),
            )
        last = number
        parts.append(CompletedPart(number, _child_text(p, String("ETag"))))
    return parts^


def _small_int(text: String) -> Int:
    """`text` as a decimal of at most 6 digits, or -1."""
    var b = text.as_bytes()
    if len(b) == 0 or len(b) > 6:
        return -1
    var n = 0
    for i in range(len(b)):
        if b[i] < UInt8(ord("0")) or b[i] > UInt8(ord("9")):
            return -1
        n = n * 10 + Int(b[i]) - ord("0")
    return n
