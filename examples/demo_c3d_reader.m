function demo_c3d_reader()
%DEMO_C3D_READER Generates synthetic gait C3D data, reads & benchmarks readers, and plots output.
%   Compatible with both MATLAB and GNU Octave.
%   Creates a temporary synthetic C3D file in TEMPDIR containing 3D sinusoidal
%   marker trajectories and ground-reaction-like analog signals, validates readback
%   across all three readers, and exports docs/demo_c3d_output.png.

    thisDir = fileparts(mfilename('fullpath'));
    repoRoot = fileparts(thisDir);
    addpath(fullfile(repoRoot, 'src'));
    addpath(fullfile(repoRoot, 'tests'));

    docsDir = fullfile(repoRoot, 'docs');
    if ~exist(docsDir, 'dir'), mkdir(docsDir); end

    randn('seed', 7); %#ok<RAND>
    tmpFile = [tempname '.c3d'];
    cleanupObj = onCleanup(@() safeDelete(tmpFile)); %#ok<NASGU>

    % Synthetic gait acquisition: 30 markers, 500 frames @ 100 Hz (5 s), 8 analog @ 1000 Hz
    nFrames = 500; nMarkers = 30; nAnalog = 8; apf = 10; fs = 100;
    t = (0:nFrames-1)' / fs;
    markers = zeros(nFrames, nMarkers, 3);
    for m = 1:nMarkers
        markers(:, m, 1) = 450 * t + 80 * sin(2 * pi * 1.0 * t + m * 0.25);
        markers(:, m, 2) = 150 * ((m <= 15) * 2 - 1) + 25 * cos(2 * pi * 0.5 * t + m * 0.2);
        markers(:, m, 3) = 120 + 700 * (m > 20) + 95 * abs(sin(pi * 1.0 * t + m * 0.3));
    end

    tA = (0:(nFrames * apf - 1))' / (fs * apf);
    analog = zeros(nFrames * apf, nAnalog);
    for ch = 1:nAnalog
        phase = (ch - 1) * 0.4;
        analog(:, ch) = max(0, 650 * sin(2 * pi * 1.0 * tA + phase) + 120 * sin(4 * pi * 1.0 * tA)) ...
            + 8 * randn(size(tA));
    end

    write_synthetic_c3d(tmpFile, markers, analog, struct('frameRate', fs, 'analogPerFrame', apf, 'scale', -0.1));
    fileMB = dir(tmpFile).bytes / (1024^2);

    readers = {@c3d_read_ultra_optimized_fixed, @c3d_read_safe_fast, @c3d_read_2gb_optimized};
    labels = {'ultra\_opt', 'safe\_fast', '2gb\_opt'};
    timesMs = zeros(1, 3);
    dataOut = cell(1, 3);
    for k = 1:3
        t0 = tic;
        dataOut{k} = readers{k}(tmpFile, false);
        timesMs(k) = toc(t0) * 1000;
    end
    d = dataOut{2};

    fprintf('Readback max marker diff vs GT: %.2e (frameRate=%g Hz, analogFrameRate=%g Hz)\n', ...
        max(abs(d.markers(:) - single(markers(:)))), d.frameRate, d.analogFrameRate);

    try
        fig = figure('Visible', 'off', 'Position', [100, 100, 1280, 420], 'Color', 'w');

        subplot(1, 3, 1);
        plot(t, squeeze(d.markers(:, 1, 3)), 'LineWidth', 1.8); hold on;
        plot(t, squeeze(d.markers(:, 16, 3)), 'LineWidth', 1.8);
        plot(t, squeeze(d.markers(:, 25, 3)), 'LineWidth', 1.8);
        grid on;
        xlabel('Time (s)'); ylabel('Vertical Z (mm)');
        title('3D Marker Trajectories (Synthetic C3D)');
        legend({'Marker 1', 'Marker 16', 'Marker 25'}, 'Location', 'best');

        subplot(1, 3, 2);
        plot(tA, d.analog(:, 1), 'LineWidth', 1.2); hold on;
        plot(tA, d.analog(:, 3), 'LineWidth', 1.2);
        grid on;
        xlabel('Time (s)'); ylabel('Analog Units');
        title(sprintf('Analog Channels (%d Hz)', d.analogFrameRate));
        legend({'Ch 1', 'Ch 3'}, 'Location', 'best');

        subplot(1, 3, 3);
        b = bar(timesMs, 0.55);
        set(b, 'FaceColor', [0.16, 0.48, 0.72]);
        set(gca, 'XTick', 1:3, 'XTickLabel', labels);
        ylabel('Read Time (ms)');
        title(sprintf('Reader Latency (%.2f MB Float C3D)', fileMB));
        grid on;
        for k = 1:3
            text(k, timesMs(k), sprintf('%.1f ms', timesMs(k)), ...
                'HorizontalAlignment', 'center', 'VerticalAlignment', 'bottom', 'FontWeight', 'bold');
        end
        ylim([0, max(timesMs) * 1.25]);

        outImg = fullfile(docsDir, 'demo_c3d_output.png');
        saveFigurePng(fig, outImg);
        close(fig);
        fprintf('Demo exported: %s\n', outImg);
    catch err
        fprintf('Note: Skipping PNG export in headless environment (%s).\n', err.message);
    end
end

function safeDelete(fpath)
    if exist(fpath, 'file'), delete(fpath); end
end

function saveFigurePng(fig, outPath)
    if exist('exportgraphics', 'file')
        exportgraphics(fig, outPath, 'Resolution', 150);
    else
        set(fig, 'PaperPositionMode', 'auto');
        print(fig, outPath, '-dpng', '-r150');
    end
end
