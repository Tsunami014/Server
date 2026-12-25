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
  crosses = {
    repo = "https://github.com/Tsunami014/crosses";
    packages = [ pkgs.python3 ];
    run = "./run.sh";
  };
  fps = {
    repo = "https://github.com/Tsunami014/FPS";
    packages = [ pkgs.minify pkgs.python3 ];
    run = "./dploy.sh";
    secrets = { "config.py" = "/etc/nixos/secrets/fps.config.py"; };
  };
  sample = {
    packages = [ pkgs.python3 ];
    build = ''
      echo "<h1>Hello!</h1>" > index.html
    '';
    run = "python3 -m http.server 2200 --bind 127.0.0.1 -d .";
  };
}
