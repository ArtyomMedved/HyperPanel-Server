$env:HYPERPANEL_PWSH="$env:ProgramFiles\PowerShell\7\pwsh.exe"
& "$env:ProgramFiles\nodejs\node.exe" "$env:ProgramFiles\HyperPanel\agent.mjs"
exit $LASTEXITCODE
