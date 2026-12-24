# Server
My server setup! Auto downloads programs and stuff from github and runs them >:)

## Using
Add

```nix
"${builtins.fetchTarball "https://github.com/Tsunami014/Server/archive/main.tar.gz"}/module.nix"
```

To some `import = [` line in your config somewhere and it should all work
