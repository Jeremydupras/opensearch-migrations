"""Render diagnostics for this synthetic workload in the public Actions job."""
import re
import sys
from collections import deque

# Drop credential material and manifests wholesale, including multi-line private keys.
sensitive = re.compile(r'(?i)(?:secret|password|passwd|authorization|bearer\s|access.?key|session.?token|id.?token|private.?key|client-certificate-data|client-key-data|certificate-authority-data|credential|docker login|\b(?:AKIA|ASIA)[A-Z0-9]{16}\b|eyJ[A-Za-z0-9_-]+\.)')
# Only surface test and tooling diagnostics. Bootstrap can emit values files, environment
# variables and full resource descriptions on failure, which stay off the Actions console.
diagnostic = re.compile(r'(?i)\b(?:error|failed|failure|warning|exception|timed out|timeout|waiting|denied|forbidden|unauthorized|unavailable|not found|not authorized|connection refused|deadline exceeded|command not found|back.?off|unschedulable|OOMKilled|console version|version)\b|(?:Error|Exception|Denied|BackOff)\b|^v?\d+\.\d+\.\d+\b')
identifiers = re.compile(r'arn:(?:aws[a-z-]*):[^\s,;)\]]+|https?://[^\s,;)\]]+|\b\d{12}\b|\b(?:\d{1,3}\.){3}\d{1,3}\b|\b[\w.+-]+@[\w.-]+\.\w+\b|[A-Za-z0-9+/=_-]{36,}')
ansi = re.compile(r'\x1b\[[0-?]*[ -/]*[@-~]')

denied_action = re.compile(r'not authorized to perform:\s*([a-z0-9-]+:[A-Za-z0-9*]+)', re.IGNORECASE)

def public_lines(source, test_output=False):
    lines = deque(maxlen=100)
    private_block = False
    for raw in source:
        line = ansi.sub('', raw).strip()
        if '-----BEGIN ' in line:
            private_block = True
        if private_block:
            if '-----END ' in line:
                private_block = False
            continue
        action = denied_action.search(line)
        if action and not line.startswith('::'):
            scope = ' by a service control policy' if 'service control policy' in line.lower() else ''
            line = f'Access denied{scope} for {action.group(1)}'
        if (not line or len(line) > 2000 or sensitive.search(line) or (not test_output and not diagnostic.search(line))
                or line[0] in '+{[<' or line.startswith('::') or any(ord(c) < 32 and c != '\t' for c in line)):
            continue
        message = identifiers.sub('[redacted]', line).replace('::', ': :')[:400]
        if not lines or lines[-1] != message:
            lines.append(message)
    return lines

if __name__ == '__main__':
    for message in public_lines(sys.stdin, test_output=sys.argv[1:] == ['--test-output']):
        print(f'  {message}')
