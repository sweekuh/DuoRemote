#!/usr/bin/env python3
"""Copies the app's platform-free code and its tests into a Swift package that builds on Linux.
   assemble.py <repository> <out dir>"""
import pathlib, re, shutil, sys

repo, out = map(pathlib.Path, sys.argv[1:])
AVAILABLE = 'Foundation|CoreGraphics|UIKit|Observation|RoyalVNCKit|Testing|DuoRemote'
ATTRIBUTE = re.compile(r'(///|//|@|$)')


def block(file, lines, name, indent=''):
    """One declaration, with its attributes and comments."""
    words = r'(nonisolated |final |private |static |@MainActor |@Suite(\(.*\))? )*(struct|enum|class|extension)'
    start = [i for i, l in enumerate(lines) if re.match(rf'{indent}{words} {name}\b', l)]
    if len(start) != 1:
        sys.exit(f'{file}: {len(start)} declarations of {name}. Update tools/linux/assemble.py.')
    top = end = start[0]
    if not lines[end].endswith('}'):
        end = next(i for i in range(end, len(lines)) if lines[i].startswith(indent + '}'))
    while top and lines[top - 1].strip() and ATTRIBUTE.match(lines[top - 1].strip()):
        top -= 1
    return lines[top:end + 1]


def without(lines, tests):
    """Leaves out tests that need a session, a screen or the Keychain, by name."""
    for test in tests:
        at = [i for i, l in enumerate(lines) if re.search(rf'func {test}\(', l)]
        if len(at) != 1:
            sys.exit(f'{len(at)} tests named {test}. Update tools/linux/assemble.py.')
        top = at[0]
        while '@Test' not in lines[top]:
            top -= 1
        end = at[0] if lines[at[0]].endswith('}') else next(i for i in range(at[0], len(lines)) if lines[i] == '    }')
        lines = lines[:top] + lines[end + 1:]
    return lines


def pick(file, names):
    """The imports of `file` and the named declarations, exactly as written. `Outer.Inner` keeps only
    Inner, inside an empty Outer."""
    lines = (repo / file).read_text().split('\n')
    kept = [l for l in lines if re.match(rf'(@preconcurrency |@testable )?import ({AVAILABLE})$', l)]
    for name in names:
        outer, _, inner = name.rpartition('.')
        found = block(file, lines, inner, '    ' if outer else '')
        kept += [''] + ([f'enum {outer} {{', *found, '}'] if outer else found)
    return '\n'.join(kept) + '\n'


def put(target, file, names=None, skip=()):
    text = pick(file, names) if names else (repo / file).read_text()
    text = '\n'.join(without(text.split('\n'), skip))
    path = out / target / pathlib.Path(file).name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


vnc = 'Vendor/RoyalVNCKit/Sources/RoyalVNCKit/'
for file in ['SDK/Input/VNCKeyCode.swift', 'SDK/Input/VNCKeyCode+ObjC.swift', 'Input/X11KeySymbols.swift',
             'SDK/VNCAuthenticationType.swift', 'SDK/VNCCredentialLimit.swift', 'ObjC/NSObjectOrAnyObject.swift',
             'Extensions/BinaryInteger+Extensions.swift',
             'Extensions/Character+Extensions.swift']:
    put('Sources/RoyalVNCKit', vnc + file)

app = 'DuoRemote/'
for file, names in {
    'Session/KeyMapping.swift': None, 'Session/ModifierState.swift': None, 'Session/CredentialPolicy.swift': None,
    'Session/VNCSession.swift': ['VNCSession.Failure', 'ControlGate', 'SkydiveShortcut', 'VoicePreparation'],
    'Keys/ModifierTap.swift': None, 'Keys/LaptopKeys.swift': None, 'Keys/MacShortcut.swift': None,
    'Remote/TouchInterpreter.swift': None, 'Remote/Loupe.swift': None, 'Remote/Viewport.swift': None,
    'Remote/InputController.swift': ['TouchIntent'],
    'Remote/PopupScout.swift': ['PopupButton', 'RGB', 'Popup', 'PopupScout', 'UpdateTracker'],
    'Hosts/Host.swift': None, 'Hosts/CredentialSheet.swift': ['CredentialText'],
    'Hosts/SessionCoordinator.swift': ['RetryPolicy'], 'Shell/SessionScreen.swift': ['FailureText'],
}.items():
    put('Sources/DuoRemote', app + file, names)

SKIP = {
    'TouchInterpreterTests.swift': ['gainRampsWithSpeed', 'slowMovementIsFinerThanTheFinger',
                                    'precisionFollowsHowSmallTheMacIsDrawn', 'aRotationThatClampsToTheWholeScreenIsFit'],
}
tests = 'DuoRemoteTests/'
for file, names in {
    'CredentialPolicyTests.swift': None, 'KeyMappingTests.swift': None, 'ModifierStateTests.swift': None,
    'ViewportTests.swift': None,
    'KeysTests.swift': ['LaptopKeysTests'],
    'TouchInterpreterTests.swift': ['TouchInterpreterTests', 'LoupeTests', 'AimTrackerTests',
                                    'ViewportFitTests', 'PopupScoutTests', 'SkydiveShortcutTests', 'VoicePreparationTests'],
}.items():
    put('Tests/DuoRemoteTests', tests + file, names, SKIP.get(file, ()))

here = pathlib.Path(__file__).parent
shutil.copy(here / 'Package.swift', out)
shutil.copytree(here / 'Sources', out / 'Sources', dirs_exist_ok=True)
