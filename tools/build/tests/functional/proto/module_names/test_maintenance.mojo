# Both maintenance.proto files are modules of one package, each under the
# name `module_names` gave it, and each module's Window is its own file's.
from maintenance_proto.agent_maintenance import Window as AgentWindow
from maintenance_proto.operator_maintenance import Window as OperatorWindow
from proto_codec import PbDecoder, PbEncoder
from std.testing import assert_equal


def main() raises:
    var agent = AgentWindow(host=String("h1"), starts_at=Int64(300))
    var enc = PbEncoder()
    agent.encode(enc)
    assert_equal(enc.hex(), "0a 02 68 31 10 ac 02")
    var dec = PbDecoder(enc.buf)
    var agent_back = AgentWindow.decode(dec)
    assert_equal(agent_back.host, "h1")
    assert_equal(String(agent_back.starts_at), "300")

    var operator = OperatorWindow(reason=String("db"), drain_minutes=Int64(5))
    var out = PbEncoder()
    operator.encode(out)
    assert_equal(out.hex(), "0a 02 64 62 10 05")
    var back = PbDecoder(out.buf)
    var operator_back = OperatorWindow.decode(back)
    assert_equal(operator_back.reason, "db")
    assert_equal(String(operator_back.drain_minutes), "5")
    print("test_maintenance: PASS")
