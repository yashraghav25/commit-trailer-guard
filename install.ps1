# Windows wrapper: runs install.sh with the sh that ships with Git for Windows.
# Same arguments as install.sh, for example:
#   .\install.ps1
#   .\install.ps1 --global
#   .\install.ps1 --repo C:\path\to\repo
#   .\install.ps1 --uninstall

$ErrorActionPreference = 'Stop'

function Find-GitSh {
    $git = Get-Command git -ErrorAction SilentlyContinue
    if ($git) {
        # git.exe lives in <GitRoot>\cmd or <GitRoot>\mingw64\bin; sh.exe in <GitRoot>\bin
        $dir = Split-Path $git.Source
        foreach ($root in @((Split-Path $dir), (Split-Path (Split-Path $dir)))) {
            $candidate = Join-Path $root 'bin\sh.exe'
            if (Test-Path $candidate) { return $candidate }
        }
    }
    $sh = Get-Command sh -ErrorAction SilentlyContinue
    if ($sh) { return $sh.Source }
    throw 'Could not find sh.exe. Install Git for Windows (https://git-scm.com) and try again.'
}

$sh = Find-GitSh
$script = (Join-Path $PSScriptRoot 'install.sh') -replace '\\', '/'
& $sh $script @args
exit $LASTEXITCODE
