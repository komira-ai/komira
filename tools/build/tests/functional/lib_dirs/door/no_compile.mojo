# Does not compile: `door_value_is_not_defined` names nothing.
@export
def door_value() abi("C") -> Int32:
    return door_value_is_not_defined()
