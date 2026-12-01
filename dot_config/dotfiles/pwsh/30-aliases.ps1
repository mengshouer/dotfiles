# Shared PowerShell aliases and lazy command stubs.

function global:Invoke-DotfilesAliasCommand {
    [CmdletBinding()]
    param(
        [Alias('Command')]
        [string]$__dotfilesAliasCommand,

        [Alias('Arguments')]
        [object[]]$__dotfilesAliasArguments,

        [Alias('Statement')]
        [string]$__dotfilesAliasStatement,

        [Parameter(ValueFromPipeline)]
        [object]$__dotfilesAliasInput
    )

    begin {
        # PowerShell marks unbound parameter tokens with a hidden note property.
        # Rebuild those tokens while keeping evaluated values as object references.
        if ($null -eq $__dotfilesAliasArguments) {
            $__dotfilesAliasArguments = @()
        }
        $__dotfilesAliasParts = [System.Collections.Generic.List[string]]::new()
        $__dotfilesAliasParts.Add($__dotfilesAliasCommand)
        for ($__dotfilesAliasIndex = 0; $__dotfilesAliasIndex -lt $__dotfilesAliasArguments.Count; $__dotfilesAliasIndex++) {
            $__dotfilesAliasArgument = $__dotfilesAliasArguments[$__dotfilesAliasIndex]
            $__dotfilesAliasParameter = if ($null -ne $__dotfilesAliasArgument) {
                $__dotfilesAliasArgument.PSObject.Properties['<CommandParameterName>']
            } else { $null }
            if (($__dotfilesAliasArgument -is [string]) -and
                ($null -ne $__dotfilesAliasParameter) -and
                ($__dotfilesAliasParameter.Value -is [string])) {
                $__dotfilesAliasToken = '-' + $__dotfilesAliasParameter.Value
                if ($__dotfilesAliasParameter.Value -notmatch '^[\p{L}\p{Nd}_?-]+$') {
                    $__dotfilesAliasTokens = $null
                    $__dotfilesAliasErrors = $null
                    [void][System.Management.Automation.Language.Parser]::ParseInput(
                        ('x ' + $__dotfilesAliasToken),
                        [ref]$__dotfilesAliasTokens,
                        [ref]$__dotfilesAliasErrors
                    )
                    if ($__dotfilesAliasErrors.Count -or $__dotfilesAliasTokens.Count -ne 3 -or
                        $__dotfilesAliasTokens[1].Kind -ne [System.Management.Automation.Language.TokenKind]::Parameter -or
                        $__dotfilesAliasTokens[1].Text -cne $__dotfilesAliasToken) {
                        throw 'Invalid alias parameter name.'
                    }
                }
                if ($__dotfilesAliasArgument.EndsWith(':', [System.StringComparison]::Ordinal)) {
                    $__dotfilesAliasIndex++
                    if ($__dotfilesAliasIndex -ge $__dotfilesAliasArguments.Count) {
                        throw 'Missing alias parameter value.'
                    }
                    $__dotfilesAliasToken += ':$__dotfilesAliasArguments[' + $__dotfilesAliasIndex + ']'
                }
                $__dotfilesAliasParts.Add($__dotfilesAliasToken)
            } else {
                $__dotfilesAliasParts.Add('$__dotfilesAliasArguments[' + $__dotfilesAliasIndex + ']')
            }
        }
        $__dotfilesAliasText = $__dotfilesAliasParts -join ' '
        if ($MyInvocation.ExpectingInput) {
            $__dotfilesAliasPipeline = [scriptblock]::Create($__dotfilesAliasText).GetSteppablePipeline($MyInvocation.CommandOrigin)
            $__dotfilesAliasPipeline.Begin($PSCmdlet)
        } else {
            # Script wrappers can reparse this invocation and resolve its value references.
            Invoke-Expression $__dotfilesAliasText
        }
    }
    process {
        if ($MyInvocation.ExpectingInput) {
            $__dotfilesAliasPipeline.Process($_)
        }
    }
    end {
        if ($MyInvocation.ExpectingInput) {
            $__dotfilesAliasPipeline.End()
        }
    }
}

function global:Set-DotfilesAlias {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string]$Command
    )

    # Bare commands can use PowerShell's own argument and pipeline forwarding.
    if ($Command -match '^[\p{L}\p{Nd}_./\\:-]+$') {
        Set-Alias -Name $Name -Value $Command -Scope Global -Force
        return
    }

    $escaped = [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($Command)
    $body = @'
begin {
    $__dotfilesAliasArguments = $args
    $__dotfilesAliasPipeline = { Invoke-DotfilesAliasCommand -Command '__DOTFILES_ALIAS_COMMAND__' -Arguments $__dotfilesAliasArguments }.GetSteppablePipeline($MyInvocation.CommandOrigin)
    $__dotfilesAliasPipeline.Begin($MyInvocation.ExpectingInput, $ExecutionContext)
}
process { $__dotfilesAliasPipeline.Process($_) }
end { $__dotfilesAliasPipeline.End() }
'@.Replace('__DOTFILES_ALIAS_COMMAND__', $escaped)

    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Command, [ref]$tokens, [ref]$parseErrors)
    $target = $null
    if (-not $parseErrors.Count -and $ast.EndBlock.Statements.Count -eq 1 -and
        $ast.EndBlock.Statements[0] -is [System.Management.Automation.Language.PipelineAst]) {
        $element = $ast.EndBlock.Statements[0].PipelineElements[-1]
        if ($element -is [System.Management.Automation.Language.CommandAst]) {
            $commandName = $element.GetCommandName()
            if ($commandName) {
                $PSModuleAutoLoadingPreference = 'None'
                $target = $ExecutionContext.InvokeCommand.GetCommand($commandName, [System.Management.Automation.CommandTypes]'Alias,Function,Filter,Cmdlet')
                while ($target -is [System.Management.Automation.AliasInfo]) {
                    $target = $target.ResolvedCommand
                }
            }
        }
    }
    if ($target -is [System.Management.Automation.CmdletInfo] -or
        ($target -is [System.Management.Automation.FunctionInfo] -and $target.CmdletBinding)) {
        # Cmdlet proxies need their own runtime to preserve upstream stop requests.
        $metadata = [System.Management.Automation.CommandMetadata]::new($target)
        [void]$metadata.Parameters.Remove('__dotfilesAliasInput')
        [void]$metadata.Parameters.Remove('__dotfilesAliasRemaining')
        $metadata.PositionalBinding = $false
        foreach ($parameter in $metadata.Parameters.Values) {
            if ($parameter.ParameterType -ne [System.Management.Automation.SwitchParameter]) {
                $parameter.ParameterType = [object]
            }
            for ($i = $parameter.Attributes.Count - 1; $i -ge 0; $i--) {
                if ($parameter.Attributes[$i] -is [System.Management.Automation.ArgumentTransformationAttribute] -or
                    $parameter.Attributes[$i] -is [System.Management.Automation.ValidateArgumentsAttribute]) {
                    $parameter.Attributes.RemoveAt($i)
                }
            }
            foreach ($parameterSet in $parameter.ParameterSets.Values) {
                $parameterSet.IsMandatory = $false
                $parameterSet.Position = [int]::MinValue
                $parameterSet.ValueFromPipeline = $false
                $parameterSet.ValueFromPipelineByPropertyName = $false
                $parameterSet.ValueFromRemainingArguments = $false
            }
        }
        $parameterNames = @($metadata.Parameters.Keys | ForEach-Object { "'" + [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($_) + "'" }) -join ', '
        $paramBlock = [System.Management.Automation.ProxyCommand]::GetParamBlock($metadata)
        if ($paramBlock.Trim()) { $paramBlock += ',' }
        # Defer positional and pipeline binding to the complete target invocation.
        $paramBlock += "`n    [Parameter(ValueFromRemainingArguments = `$true, DontShow = `$true)]`n    [object[]]`$__dotfilesAliasRemaining = @(),"
        $paramBlock += "`n    [Parameter(ValueFromPipeline = `$true, DontShow = `$true)]`n    [object]`$__dotfilesAliasInput"
        $dynamic = ''
        $targetAst = if ($target -is [System.Management.Automation.FunctionInfo]) { $target.ScriptBlock.Ast } else { $null }
        if ($targetAst -is [System.Management.Automation.Language.FunctionDefinitionAst]) { $targetAst = $targetAst.Body }
        if (($target -is [System.Management.Automation.CmdletInfo] -and
            [System.Management.Automation.IDynamicParameters].IsAssignableFrom($target.ImplementingType)) -or
            ($null -ne $targetAst -and $targetAst.DynamicParamBlock)) {
            $qualifiedName = if ($target.ModuleName) { $target.ModuleName + '\' + $target.Name } else { $target.Name }
            $qualifiedName = [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($qualifiedName)
            $dynamic = @'
dynamicparam {
    $__dotfilesAliasDynamicTarget = $ExecutionContext.InvokeCommand.GetCommand('__DOTFILES_ALIAS_TARGET__', [System.Management.Automation.CommandTypes]::__DOTFILES_ALIAS_TYPE__, $PSBoundParameters)
    $__dotfilesAliasDynamicParameters = [System.Management.Automation.RuntimeDefinedParameterDictionary]::new()
    if ($null -ne $__dotfilesAliasDynamicTarget) {
        foreach ($__dotfilesAliasDynamicParameter in $__dotfilesAliasDynamicTarget.Parameters.Values) {
            if ($__dotfilesAliasDynamicParameter.IsDynamic -and -not $MyInvocation.MyCommand.Parameters.ContainsKey($__dotfilesAliasDynamicParameter.Name)) {
                $__dotfilesAliasDynamicAttributes = [System.Collections.ObjectModel.Collection[System.Attribute]]::new()
                foreach ($__dotfilesAliasDynamicAttribute in $__dotfilesAliasDynamicParameter.Attributes) {
                    if ($__dotfilesAliasDynamicAttribute -is [System.Management.Automation.ParameterAttribute]) {
                        $__dotfilesAliasDynamicBinding = [System.Management.Automation.ParameterAttribute]::new()
                        $__dotfilesAliasDynamicBinding.ParameterSetName = $__dotfilesAliasDynamicAttribute.ParameterSetName
                        $__dotfilesAliasDynamicBinding.DontShow = $__dotfilesAliasDynamicAttribute.DontShow
                        $__dotfilesAliasDynamicAttributes.Add($__dotfilesAliasDynamicBinding)
                    } elseif ($__dotfilesAliasDynamicAttribute -isnot [System.Management.Automation.ArgumentTransformationAttribute] -and
                        $__dotfilesAliasDynamicAttribute -isnot [System.Management.Automation.ValidateArgumentsAttribute]) {
                        $__dotfilesAliasDynamicAttributes.Add($__dotfilesAliasDynamicAttribute)
                    }
                }
                $__dotfilesAliasDynamicType = if ($__dotfilesAliasDynamicParameter.ParameterType -eq [System.Management.Automation.SwitchParameter]) {
                    [System.Management.Automation.SwitchParameter]
                } else { [object] }
                $__dotfilesAliasDynamicParameters.Add($__dotfilesAliasDynamicParameter.Name,
                    [System.Management.Automation.RuntimeDefinedParameter]::new($__dotfilesAliasDynamicParameter.Name, $__dotfilesAliasDynamicType, $__dotfilesAliasDynamicAttributes))
            }
        }
    }
    $__dotfilesAliasDynamicParameters
}
'@.Replace('__DOTFILES_ALIAS_TARGET__', $qualifiedName).Replace('__DOTFILES_ALIAS_TYPE__', $target.CommandType.ToString())
        }
        $parameterNames = '@(' + $parameterNames + ')'
        $binding = [System.Management.Automation.ProxyCommand]::GetCmdletBindingAttribute($metadata)
        $body = $binding + "`nparam(`n" + $paramBlock + "`n)`n" + $dynamic + "`n" + @'
begin {
    $__dotfilesAliasParameterNames = __DOTFILES_ALIAS_PARAMETER_NAMES__
    $__dotfilesAliasBoundParameters = @{}
    foreach ($__dotfilesAliasKey in $PSBoundParameters.Keys) {
        if ($__dotfilesAliasKey -ne '__dotfilesAliasRemaining') {
            $__dotfilesAliasBoundParameters[$__dotfilesAliasKey] = $PSBoundParameters[$__dotfilesAliasKey]
        }
    }
    if ($__dotfilesAliasParameterNames.Count) {
        Microsoft.PowerShell.Utility\Remove-Variable -Name $__dotfilesAliasParameterNames -Scope Local
    }
    $__dotfilesAliasPipeline = { __DOTFILES_ALIAS_COMMAND__ @__dotfilesAliasRemaining @__dotfilesAliasBoundParameters }.GetSteppablePipeline($MyInvocation.CommandOrigin)
    $__dotfilesAliasPipeline.Begin($PSCmdlet)
}
process { $__dotfilesAliasPipeline.Process($_) }
end { $__dotfilesAliasPipeline.End() }
'@.Replace('__DOTFILES_ALIAS_COMMAND__', $Command).Replace('__DOTFILES_ALIAS_PARAMETER_NAMES__', $parameterNames)
    }

    if (Get-Alias -Name $Name -ErrorAction SilentlyContinue) {
        Remove-Item -LiteralPath "Alias:$Name" -Force -Confirm:$false -ErrorAction SilentlyContinue
    }
    Set-Item -LiteralPath "Function:global:$Name" -Value $body
}

function global:_al {
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Definition
    )

    $name, $command = $Definition -split "=", 2
    Set-DotfilesAlias -Name $name -Command $command
}

Set-DotfilesAlias -Name j     -Command 'z'
Set-DotfilesAlias -Name ji    -Command 'zi'

Set-DotfilesAlias -Name ..    -Command 'Set-Location ..'
Set-DotfilesAlias -Name ...   -Command 'Set-Location ../..'

Set-DotfilesAlias -Name ll    -Command 'Get-ChildItem -Force'
Set-DotfilesAlias -Name la    -Command 'Get-ChildItem -Force -Hidden'
Set-DotfilesAlias -Name l     -Command 'Get-ChildItem'

Set-DotfilesAlias -Name g     -Command 'git'
Set-DotfilesAlias -Name gs    -Command 'git status'
Set-DotfilesAlias -Name gst   -Command 'git stash'
Set-DotfilesAlias -Name ga    -Command 'git add'
Set-DotfilesAlias -Name gaa   -Command 'git add .'
Set-DotfilesAlias -Name gct   -Command 'git commit'
Set-DotfilesAlias -Name gph   -Command 'git push'
Set-DotfilesAlias -Name gpl   -Command 'git pull'
Set-DotfilesAlias -Name gch   -Command 'git checkout'
Set-DotfilesAlias -Name gr1   -Command 'git reset --soft HEAD~1'
Set-DotfilesAlias -Name glg   -Command 'git log --oneline --graph'

Set-DotfilesAlias -Name nr    -Command 'npm run'

Set-DotfilesAlias -Name c     -Command 'code .'

Set-DotfilesAlias -Name d     -Command 'docker'
Set-DotfilesAlias -Name dc    -Command 'docker compose'

Set-DotfilesAlias -Name py    -Command 'python'
Set-DotfilesAlias -Name uvpy  -Command 'uv run python'
Set-DotfilesAlias -Name uvpip -Command 'uv pip'

Set-DotfilesAlias -Name ard   -Command 'aria2c --summary-interval=10 -x 3 --allow-overwrite=true -Z'

Set-DotfilesAlias -Name s     -Command 'scoop'

# Lazy-load heavy interactive commands (opendir, toclip, elocal*) on first call.
function global:Import-DotfilesLazyCommands {
    . ([System.IO.Path]::Combine($HOME, ".config\dotfiles\pwsh\lazy-commands.ps1"))
}

function global:opendir {
    Import-DotfilesLazyCommands
    opendir @args
}

function global:toclip {
    Import-DotfilesLazyCommands
    if ($MyInvocation.ExpectingInput) {
        @($input) | toclip @args
    } else {
        toclip @args
    }
}

function global:elocal     { Import-DotfilesLazyCommands; elocal @args }
function global:elocalenv  { Import-DotfilesLazyCommands; elocalenv @args }
function global:egit       { Import-DotfilesLazyCommands; egit @args }
function global:egitignore { Import-DotfilesLazyCommands; egitignore @args }
