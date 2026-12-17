# Point kubectl and helm at the cluster of one environment, in the current PowerShell
# session. Must be dot-sourced (a script run normally cannot change the caller's
# environment):
#
#   . .\scripts\use-env.ps1 preprod
#
# Sets $env:KUBECONFIG to ansible\.kube\kubeconfig-<env> (written by "make config ENV=...")
# and $env:VAE_ENV, then shows the active context. The API is reached through the SSH
# tunnel: "make tunnel ENV=<env>" in another terminal (local port 6443, one tunnel at a time).
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('preprod', 'prod')]
    [string]$Environment
)

if ($MyInvocation.InvocationName -ne '.') {
    Write-Error 'This script must be dot-sourced: . .\scripts\use-env.ps1 <preprod|prod>'
    exit 2
}

$kubeconfig = Join-Path (Split-Path -Parent $PSScriptRoot) "ansible\.kube\kubeconfig-$Environment"
if (-not (Test-Path -LiteralPath $kubeconfig -PathType Leaf)) {
    Write-Error "Missing ${kubeconfig}: run `"make config ENV=$Environment`" first."
    return
}

$env:KUBECONFIG = (Resolve-Path -LiteralPath $kubeconfig).Path
$env:VAE_ENV = $Environment
Write-Host "KUBECONFIG=$env:KUBECONFIG"
if (Get-Command kubectl -ErrorAction SilentlyContinue) {
    Write-Host "Context: $(kubectl config current-context 2>$null)"
}
Write-Host "Tunnel needed in another terminal: make tunnel ENV=$Environment"
