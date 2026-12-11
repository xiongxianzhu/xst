# Preserve profile-defined output handlers. Only the final console display of
# native filesystem objects needs logical rows that can reflow after a resize.
if ((Get-Command Out-Default).CommandType -eq 'Cmdlet') {
    function global:Out-Default {
        [CmdletBinding(RemotingCapability='None')]
        param([switch]$Transcript, [Parameter(ValueFromPipeline=$true)][psobject]$InputObject)
        begin {
            $directory = $null
            $native = { Microsoft.PowerShell.Core\Out-Default @PSBoundParameters }.GetSteppablePipeline($MyInvocation.CommandOrigin)
            $native.Begin($PSCmdlet)
        }
        process {
            if (!$Transcript -and $InputObject -is [IO.FileSystemInfo] -and
                $InputObject.PSObject.TypeNames[0] -in 'System.IO.FileInfo','System.IO.DirectoryInfo' -and
                $InputObject.PSProvider.Name -eq 'FileSystem') {
                $folder = $InputObject -is [IO.DirectoryInfo]
                $parent = if ($folder) { $InputObject.Parent.FullName } else { $InputObject.DirectoryName }
                if ($null -eq $directory -or $directory -ne $parent) {
                    $directory = [string]$parent
                    $native.Process('')
                    $native.Process(('    Directory: {0}' -f $directory))
                    $native.Process('')
                    $native.Process(('{0,-6}  {1,-16}  {2,12}  {3}' -f 'Mode','LastWriteTime','Length','Name'))
                    $native.Process(('{0,-6}  {1,-16}  {2,12}  {3}' -f '----','-------------','------','----'))
                }
                $length = if (!$folder) { $InputObject.Length }
                $native.Process(('{0,-6}  {1:yyyy-MM-dd HH:mm}  {2,12}  {3}' -f
                    $InputObject.Mode,$InputObject.LastWriteTime,$length,$InputObject.Name))
            } else {
                $directory = $null
                $native.Process($_)
            }
        }
        end { $native.End() }
    }
}

$global:__xstPrompt = $function:prompt
function global:prompt {
    $rendered = & $global:__xstPrompt
    $loc = Get-Location
    if ($loc.Provider.Name -eq 'FileSystem') {
        $prefix = 'xst-cwd:'
        $entry = Get-History -Count 1
        if ($entry -and $entry.Id -ne $global:__xstHistoryId) {
            $global:__xstHistoryId = $entry.Id
            if (($entry.EndExecutionTime - $entry.StartExecutionTime).TotalSeconds -ge 10) {
                $prefix = 'xst-done-cwd:'
            }
        }
        $Host.UI.RawUI.WindowTitle = $prefix + $loc.ProviderPath
    }
    ([char]27).ToString()+']133;A'+[char]7+$rendered+[char]27+']133;B'+[char]7
}
