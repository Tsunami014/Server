pkgs: {
  website = {
    repo = "https://github.com/Tsunami014/Website";
    packages = [ pkgs.minify pkgs.python3 ];
    build = "./build.sh";
    run = "python3 -m http.server 2203 --bind 127.0.0.1 -d out/";
  };
  cherry = {
    repo = "https://github.com/Tsunami014/Cherry";
    packages = [ pkgs.python3 ];
    envFile = "/etc/nixos/secrets/cherry.env";
    build = ''
      python3 -m venv .venv
      .venv/bin/pip install -r requirements.txt
    '';
    run = ".venv/bin/python main.py";
  };
}
