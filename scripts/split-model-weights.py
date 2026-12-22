#!/usr/bin/env python3
"""Move the weights of an ONNX model into a file next to it.

The speech engine then reads them straight from disk as needed, instead of
holding a copy in memory. Needs only Python itself.

Usage: split-model-weights.py MODEL.onnx
"""

import os
import sys

MIN_BYTES = 4096
ALIGNMENT = 4096

# Field numbers from onnx.proto.
MODEL_GRAPH = 7
GRAPH_NODE = 1
GRAPH_INITIALIZER = 5
NODE_ATTRIBUTE = 5
ATTRIBUTE_TENSOR = 5
TENSOR_RAW_DATA = 9
TENSOR_EXTERNAL_DATA = 13
TENSOR_DATA_LOCATION = 14


def read_varint(data, at):
    value = shift = 0
    while True:
        byte = data[at]
        at += 1
        value |= (byte & 0x7F) << shift
        if byte < 0x80:
            return value, at
        shift += 7


def varint(value):
    out = bytearray()
    while value > 0x7F:
        out.append(value & 0x7F | 0x80)
        value >>= 7
    out.append(value)
    return bytes(out)


def fields(data):
    """Yields (field number, its bytes including the tag, its content or None)."""
    at = 0
    while at < len(data):
        start = at
        tag, at = read_varint(data, at)
        kind = tag & 7
        content = None
        if kind == 0:
            _, at = read_varint(data, at)
        elif kind == 1:
            at += 8
        elif kind == 2:
            size, at = read_varint(data, at)
            content = data[at : at + size]
            at += size
        elif kind == 5:
            at += 4
        else:
            raise ValueError("not an ONNX model")
        if at > len(data):
            raise ValueError("the model is cut short")
        yield tag >> 3, data[start:at], content


def field(number, content):
    return varint(number << 3 | 2) + varint(len(content)) + content


def split_tensor(tensor, weights, location):
    parts = list(fields(tensor))
    numbers = {number for number, _, _ in parts}
    raw = next((content for number, _, content in parts if number == TENSOR_RAW_DATA), None)
    if raw is None or len(raw) < MIN_BYTES or TENSOR_EXTERNAL_DATA in numbers:
        return tensor
    weights.write(b"\0" * (-weights.tell() % ALIGNMENT))
    entries = {"location": location, "offset": str(weights.tell()), "length": str(len(raw))}
    weights.write(raw)
    out = [part for number, part, _ in parts if number not in (TENSOR_RAW_DATA, TENSOR_DATA_LOCATION)]
    for key, value in entries.items():
        out.append(field(TENSOR_EXTERNAL_DATA, field(1, key.encode()) + field(2, value.encode())))
    out.append(varint(TENSOR_DATA_LOCATION << 3) + varint(1))
    return b"".join(out)


def split_inside(data, path, weights, location):
    """Splits every tensor reached by following the field numbers in path."""
    if not path:
        return split_tensor(data, weights, location)
    return b"".join(
        field(number, split_inside(content, path[1:], weights, location)) if number == path[0] else bytes(part)
        for number, part, content in fields(data)
    )


def split_graph(graph, weights, location):
    # Weights are the graph's initializers, or constants inside its operations.
    graph = split_inside(graph, [GRAPH_INITIALIZER], weights, location)
    return split_inside(memoryview(graph), [GRAPH_NODE, NODE_ATTRIBUTE, ATTRIBUTE_TENSOR], weights, location)


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    path = sys.argv[1]
    location = os.path.basename(path) + ".weights"
    weights_path = path + ".weights"
    if os.path.exists(weights_path):
        return  # Already done. Doing it again would replace the weights with nothing.
    with open(path, "rb") as file:
        model = memoryview(file.read())
    with open(weights_path + ".tmp", "wb") as weights:
        out = b"".join(
            field(number, split_graph(content, weights, location)) if number == MODEL_GRAPH else bytes(part)
            for number, part, content in fields(model)
        )
    with open(path + ".tmp", "wb") as file:
        file.write(out)
    os.replace(weights_path + ".tmp", weights_path)
    os.replace(path + ".tmp", path)


if __name__ == "__main__":
    main()
