"""Read-only inner command/response parsing for WHOOP 5/MG captures.

The 0x24 counter/status layout is a *candidate* derived from community notes.
Callers must not infer success without capture-verified firmware semantics.
"""
from dataclasses import dataclass


@dataclass(frozen=True)
class Command:
    sequence: int
    opcode: int
    parameters: bytes


@dataclass(frozen=True)
class ResponseCandidate:
    sequence: int
    opcode: int
    counter: int
    status: int
    payload: bytes


def parse_command(body: bytes) -> Command:
    if len(body) < 3 or body[0] != 0x23:
        raise ValueError("not a complete 0x23 command")
    return Command(body[1], body[2], body[3:])


def parse_response_candidate(body: bytes) -> ResponseCandidate:
    if len(body) < 5 or body[0] != 0x24:
        raise ValueError("not a complete 0x24 response candidate")
    return ResponseCandidate(body[1], body[2], body[3], body[4], body[5:])


def response_matches(command: Command, response: ResponseCandidate) -> bool:
    return command.sequence == response.sequence and command.opcode == response.opcode
