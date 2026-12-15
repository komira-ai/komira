# Files of another package and of this one, staged at their paths under
# `strip_import_prefix`, generate one package: Fleet (this package's file)
# refers to Host (the other package's) through the import protoc resolved.
from fleet_proto.drain import Drain
from fleet_proto.fleet import Fleet
from fleet_proto.host import Host
from proto_codec import PbDecoder, PbEncoder
from std.testing import assert_equal, assert_true


def main() raises:
    var host = Host(name=String("h1"), generation=Int64(5))
    var fleet = Fleet(name=String("f"), lead=Optional(host^))
    var enc = PbEncoder()
    fleet.encode(enc)
    # field 1: "f"; field 2: the 6 bytes of the Host.
    assert_equal(enc.hex(), "0a 01 66 12 06 0a 02 68 31 10 05")
    var dec = PbDecoder(enc.buf)
    var back = Fleet.decode(dec)
    assert_equal(back.name, "f")
    assert_true(Bool(back.lead))
    assert_equal(back.lead.value().name, "h1")
    assert_equal(String(back.lead.value().generation), "5")

    var drain = Drain(reason=String("db"))
    var out = PbEncoder()
    drain.encode(out)
    assert_equal(out.hex(), "0a 02 64 62")
    print("test_fleet: PASS")
