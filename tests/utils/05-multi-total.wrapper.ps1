$cfg = Get-Content -LiteralPath $args[0] -Raw -Encoding UTF8 | ConvertFrom-Json
Set-Location -LiteralPath $cfg.root
$params = @{
    Profile = $cfg.profile
    TimeoutSeconds = [int]$cfg.timeout
    MetricsIntervalMs = 250
    HoldBeforeResumeMs = [int]$cfg.hold
    LogPath = $cfg.log
    TestFault = $cfg.test_fault
    PythonArgs = @($cfg.py_args)
}
if ([int]$cfg.limit -gt 0) { $params['LimitMiB'] = [int]$cfg.limit }
& $cfg.launcher @params
exit $LASTEXITCODE
