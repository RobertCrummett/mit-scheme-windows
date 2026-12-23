# Check that src/microcode/cmpauxmd/x86-64.asm (MASM) is the same code as
# x86-64.s (GNU as), after gas-to-masm.py has translated one into the
# other.  Needs both toolchains: MinGW-w64 (gcc, ld, objdump) on PATH
# and Visual Studio's ml64 (found with vswhere).
#
# Each file is assembled and linked by GNU ld alone, at the same address,
# with the same addresses for the C variables it uses, so that every
# reference is resolved the same way; then the two programs are
# disassembled and compared instruction by instruction: the same
# instruction at the same address, and the same target for each address
# operand.  Alternative encodings of one instruction (mov r,r has two)
# compare equal, as they disassemble the same.  So that MASM's labels show
# in the disassembly as GNU as's do, the MASM copy assembled here makes
# every label public.
$ErrorActionPreference = 'Stop'
$Work = Join-Path $env:TEMP 'mit-scheme-check-masm'
$here = Join-Path $PSScriptRoot '..\src\microcode\cmpauxmd' | Resolve-Path
$s = Join-Path $here 'x86-64.s'
$asm = Join-Path $here 'x86-64.asm'
New-Item -ItemType Directory -Force $Work | Out-Null
if (-not (Get-Command ml64 -ErrorAction SilentlyContinue)) {
  $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  $vs = & $vswhere -latest -products * -property installationPath
  $env:PATH = (Split-Path $vswhere) + ";$env:PATH"   # vcvars64 runs it too
  cmd /d /c "`"$vs\VC\Auxiliary\Build\vcvars64.bat`" >nul && set" | ForEach-Object {
    if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "env:$($Matches[1])" -Value $Matches[2] }
  }
}

# The MASM copy with every label public.
$text = Get-Content $asm
$labels = $text | ForEach-Object {
    if ($_ -match '^([A-Za-z_][A-Za-z_0-9]*)(:| real8 | dq )') { $Matches[1] }
}
$public = $text | ForEach-Object { if ($_ -match '^public (\S+)') { $Matches[1] } }
$extra = $labels | Where-Object { $public -notcontains $_ } | ForEach-Object { "public $_" }
$copy = Join-Path $Work 'all-public.asm'
$text | ForEach-Object { if ($_ -eq 'option casemap:none') { $_; $extra } else { $_ } } |
    Set-Content -Encoding ascii $copy

& gcc -c -o (Join-Path $Work 'gas.o') $s
if ($LASTEXITCODE) { throw 'gcc could not assemble the .s file' }
$out = & ml64 /nologo /c /Fo(Join-Path $Work 'masm.obj') $copy
if ($LASTEXITCODE) { $out; throw 'ml64 could not assemble the .asm file' }

# The C variables, at the same (made-up) addresses for both.
$externs = @('Free', 'Registers', 'heap_alloc_limit', 'heap_end',
    'memory_block_start', 'stack_guard', 'stack_pointer', 'stack_start',
    'utility_table')
$defs = @(); $externAt = @{}; [uint64]$address = 0x140100000
foreach ($e in $externs) {
    $defs += "--defsym=$e=0x$('{0:x}' -f $address)"; $externAt[$address] = $e; $address += 0x100
}

function Get-Listing([string]$obj) {
    $exe = [IO.Path]::ChangeExtension($obj, '.exe')
    # (ld warns that the made-up addresses are outside the image.)
    $ErrorActionPreference = 'Continue'
    & ld --image-base=0x140000000 --section-start=.text=0x140001000 `
        -e within_c_stack --no-gc-sections -o $exe $obj @defs 2>$null
    if ($LASTEXITCODE) { throw "ld could not link $obj" }
    # Each program's own symbols, by address (the linker's own, which can
    # share an address with a label, left out), and the C variables'.
    $names = @{}
    foreach ($k in $externAt.Keys) { $names[$k] = $externAt[$k] }
    & nm $exe | ForEach-Object {
        if ($_ -match '^([0-9a-f]+) [A-Za-z] ([A-Za-z_][A-Za-z_0-9]*)$' -and $Matches[2] -notmatch '^__') {
            $names[[Convert]::ToUInt64($Matches[1], 16)] = $Matches[2]
        }
    }
    # Instructions only, without encodings; an address operand or a jump
    # target by the name of what is there (data lies in different places
    # in the two programs).
    # The linker's own words (__CTOR_LIST__ ...) follow the code.
    $inCode = $true
    & objdump -d -M intel --no-show-raw-insn $exe | ForEach-Object {
        if ($_ -match '^[0-9a-f]+ <__') { $inCode = $false }
        elseif ($_ -match '^[0-9a-f]+ <') { $inCode = $true }
        if ($inCode -and $_ -match '^\s+([0-9a-f]+):\s+(\S.*)$') {
            $at = $Matches[1]
            $insn = $Matches[2] -replace '\s+', ' ' -replace ' $', ''
            if ($insn -match '^(.*)\[rip\+0x[0-9a-f]+\](.*?) # ([0-9a-f]+)( <[^>]*>)?$') {
                $target = [Convert]::ToUInt64($Matches[3], 16)
                $name = if ($names.ContainsKey($target)) { $names[$target] } else { '0x' + $Matches[3] }
                $insn = "$($Matches[1])[$name]$($Matches[2])"
            }
            elseif ($insn -match '^(j[a-z]+|call) ([0-9a-f]+)( <[^>]*>)?$') {
                $target = [Convert]::ToUInt64($Matches[2], 16)
                $name = if ($names.ContainsKey($target)) { $names[$target] } else { '0x' + $Matches[2] }
                $insn = "$($Matches[1]) $name"
            }
            if ($insn -ne 'nop' -and $insn -notmatch '^(xchg ax,ax|nop |data16|cs nop|int3)') {
                "$at $insn"
            }
        }
    }
}
$gas = @(Get-Listing (Join-Path $Work 'gas.o'))
$masm = @(Get-Listing (Join-Path $Work 'masm.obj'))
$diff = Compare-Object $gas $masm -SyncWindow 0
"instructions: GNU as $($gas.Count), MASM $($masm.Count)"
if ($diff) {
    $diff | Select-Object -First 40 | ForEach-Object { "{0} {1}" -f $_.SideIndicator, $_.InputObject }
    throw "the two assemblies differ ($(@($diff).Count) lines)"
}
'the same code'
